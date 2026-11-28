#!/usr/bin/env swift
// uc-probe.swift — Universal Control pointer probe (read-only diagnostic)
//
// Usage:
//   swift tools/uc-probe.swift [--seconds N] [--interval-ms M]
//
// Output structure:
// Header line:
//   uc-probe v1 macOS <version> displays=<count> <id:WxH@x,y ...>
//
// Sample lines (tab-separated, 10 fields):
//   1. time_ms        - Monotonic milliseconds elapsed since probe start
//   2. cg_x           - CGEvent pointer location X (Quartz coordinates, top-left origin)
//   3. cg_y           - CGEvent pointer location Y (Quartz coordinates, top-left origin)
//   4. ns_x           - NSEvent pointer location X (AppKit coordinates, bottom-left origin)
//   5. ns_y           - NSEvent pointer location Y (AppKit coordinates, bottom-left origin)
//   6. display        - Local display ID containing CG point, or "none"
//   7. outer_edge     - "true" if CG point is within 2 px of an outer edge of display union, else "false"
//   8. idle_sec       - Seconds since last mouseMoved event (combined session state)
//   9. cursor_visible - "true" if CGCursorIsVisible() is true, else "false"
//  10. frontmost      - Frontmost application bundle identifier, or "none"

import Darwin
import Foundation
import CoreGraphics
import AppKit

// Dynamic linkage to CGCursorIsVisible (C API in ApplicationServices/CoreGraphics)
@_silgen_name("CGCursorIsVisible")
func CGCursorIsVisible() -> DarwinBoolean

// MARK: - Geometry helpers for outer-edge detection

struct DisplayEdgeSegment {
    let isHorizontal: Bool
    let coord: CGFloat  // y for horizontal, x for vertical
    let start: CGFloat  // min x or min y
    let end: CGFloat    // max x or max y
}

struct SpanInterval {
    let start: CGFloat
    let end: CGFloat
}

func subtractInterval(from spans: [SpanInterval], removing: SpanInterval) -> [SpanInterval] {
    var result: [SpanInterval] = []
    for span in spans {
        if removing.end <= span.start || removing.start >= span.end {
            result.append(span)
        } else {
            if removing.start > span.start {
                result.append(SpanInterval(start: span.start, end: removing.start))
            }
            if removing.end < span.end {
                result.append(SpanInterval(start: removing.end, end: span.end))
            }
        }
    }
    return result
}

func computeOuterEdges(displayBounds: [CGRect]) -> [DisplayEdgeSegment] {
    var outerSegments: [DisplayEdgeSegment] = []

    for (i, r1) in displayBounds.enumerated() {
        var topSpans = [SpanInterval(start: r1.minX, end: r1.maxX)]
        var bottomSpans = [SpanInterval(start: r1.minX, end: r1.maxX)]
        var leftSpans = [SpanInterval(start: r1.minY, end: r1.maxY)]
        var rightSpans = [SpanInterval(start: r1.minY, end: r1.maxY)]

        for (j, r2) in displayBounds.enumerated() {
            if i == j { continue }

            // Check top edge of r1 against r2
            if abs(r2.maxY - r1.minY) <= 1.0 || (r2.minY < r1.minY && r2.maxY > r1.minY) {
                let overlapMin = max(r1.minX, r2.minX)
                let overlapMax = min(r1.maxX, r2.maxX)
                if overlapMax > overlapMin {
                    topSpans = subtractInterval(from: topSpans, removing: SpanInterval(start: overlapMin, end: overlapMax))
                }
            }

            // Check bottom edge of r1 against r2
            if abs(r2.minY - r1.maxY) <= 1.0 || (r2.minY < r1.maxY && r2.maxY > r1.maxY) {
                let overlapMin = max(r1.minX, r2.minX)
                let overlapMax = min(r1.maxX, r2.maxX)
                if overlapMax > overlapMin {
                    bottomSpans = subtractInterval(from: bottomSpans, removing: SpanInterval(start: overlapMin, end: overlapMax))
                }
            }

            // Check left edge of r1 against r2
            if abs(r2.maxX - r1.minX) <= 1.0 || (r2.minX < r1.minX && r2.maxX > r1.minX) {
                let overlapMin = max(r1.minY, r2.minY)
                let overlapMax = min(r1.maxY, r2.maxY)
                if overlapMax > overlapMin {
                    leftSpans = subtractInterval(from: leftSpans, removing: SpanInterval(start: overlapMin, end: overlapMax))
                }
            }

            // Check right edge of r1 against r2
            if abs(r2.minX - r1.maxX) <= 1.0 || (r2.minX < r1.maxX && r2.maxX > r1.maxX) {
                let overlapMin = max(r1.minY, r2.minY)
                let overlapMax = min(r1.maxY, r2.maxY)
                if overlapMax > overlapMin {
                    rightSpans = subtractInterval(from: rightSpans, removing: SpanInterval(start: overlapMin, end: overlapMax))
                }
            }
        }

        for span in topSpans {
            outerSegments.append(DisplayEdgeSegment(isHorizontal: true, coord: r1.minY, start: span.start, end: span.end))
        }
        for span in bottomSpans {
            outerSegments.append(DisplayEdgeSegment(isHorizontal: true, coord: r1.maxY, start: span.start, end: span.end))
        }
        for span in leftSpans {
            outerSegments.append(DisplayEdgeSegment(isHorizontal: false, coord: r1.minX, start: span.start, end: span.end))
        }
        for span in rightSpans {
            outerSegments.append(DisplayEdgeSegment(isHorizontal: false, coord: r1.maxX, start: span.start, end: span.end))
        }
    }

    return outerSegments
}

func isPointWithinOuterEdge(point: CGPoint, segments: [DisplayEdgeSegment], tolerance: CGFloat = 2.0) -> Bool {
    let tolSq = tolerance * tolerance + 1e-9
    for seg in segments {
        if seg.isHorizontal {
            let clampedX = max(seg.start, min(seg.end, point.x))
            let dx = point.x - clampedX
            let dy = point.y - seg.coord
            if (dx * dx + dy * dy) <= tolSq {
                return true
            }
        } else {
            let clampedY = max(seg.start, min(seg.end, point.y))
            let dx = point.x - seg.coord
            let dy = point.y - clampedY
            if (dx * dx + dy * dy) <= tolSq {
                return true
            }
        }
    }
    return false
}

// MARK: - CLI Argument Parsing

var durationSeconds: Double = 60.0
var intervalMs: UInt64 = 100

var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let arg = args.removeFirst()
    if arg == "--seconds" {
        guard let valStr = args.first, let val = Double(valStr), val >= 0 else {
            fputs("Error: --seconds requires a non-negative number\n", stderr)
            exit(1)
        }
        args.removeFirst()
        durationSeconds = val
    } else if arg.hasPrefix("--seconds=") {
        let valStr = String(arg.dropFirst("--seconds=".count))
        guard let val = Double(valStr), val >= 0 else {
            fputs("Error: --seconds requires a non-negative number\n", stderr)
            exit(1)
        }
        durationSeconds = val
    } else if arg == "--interval-ms" {
        guard let valStr = args.first, let val = UInt64(valStr), val > 0 else {
            fputs("Error: --interval-ms requires a positive integer\n", stderr)
            exit(1)
        }
        args.removeFirst()
        intervalMs = val
    } else if arg.hasPrefix("--interval-ms=") {
        let valStr = String(arg.dropFirst("--interval-ms=".count))
        guard let val = UInt64(valStr), val > 0 else {
            fputs("Error: --interval-ms requires a positive integer\n", stderr)
            exit(1)
        }
        intervalMs = val
    } else if arg == "-h" || arg == "--help" {
        print("Usage: swift tools/uc-probe.swift [--seconds N] [--interval-ms M]")
        print("Defaults: --seconds 60 --interval-ms 100")
        exit(0)
    } else {
        fputs("Error: unrecognized argument: \(arg)\n", stderr)
        exit(1)
    }
}

// MARK: - Active Displays & Header

func fetchActiveDisplays() -> [(id: CGDirectDisplayID, bounds: CGRect)] {
    var count: UInt32 = 0
    CGGetActiveDisplayList(0, nil, &count)
    guard count > 0 else { return [] }
    var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
    CGGetActiveDisplayList(count, &displays, &count)
    return displays.map { ($0, CGDisplayBounds($0)) }
}

let osVersion = ProcessInfo.processInfo.operatingSystemVersion
let versionStr = "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)"

let initialDisplays = fetchActiveDisplays()
let displayDescs = initialDisplays.map { d in
    "\(d.id):\(Int(d.bounds.width))x\(Int(d.bounds.height))@\(Int(d.bounds.origin.x)),\(Int(d.bounds.origin.y))"
}
let displayHeaderPart = displayDescs.isEmpty ? "displays=0" : "displays=\(initialDisplays.count) \(displayDescs.joined(separator: " "))"
print("uc-probe v1 macOS \(versionStr) \(displayHeaderPart)")
fflush(stdout)

// MARK: - Sampling Loop

let startTimeNs = DispatchTime.now().uptimeNanoseconds
let totalDurationNs = UInt64(durationSeconds * 1_000_000_000.0)

var lastPrintedMs: Int64 = -1
var lastPrintedSig: String = ""

while true {
    let nowNs = DispatchTime.now().uptimeNanoseconds
    let elapsedNs = nowNs >= startTimeNs ? (nowNs - startTimeNs) : 0
    let elapsedMs = Int64(elapsedNs / 1_000_000)

    // 1. CGEvent location (Quartz top-left)
    let cgPoint = CGEvent(source: nil)?.location
    let cgX = cgPoint != nil ? String(format: "%.2f", cgPoint!.x) : "none"
    let cgY = cgPoint != nil ? String(format: "%.2f", cgPoint!.y) : "none"

    // 2. NSEvent location (AppKit bottom-left)
    let nsPoint = NSEvent.mouseLocation
    let nsX = String(format: "%.2f", nsPoint.x)
    let nsY = String(format: "%.2f", nsPoint.y)

    // 3. Display containing CG point
    var displayStr = "none"
    if let cg = cgPoint {
        var containingId: CGDirectDisplayID = 0
        var matchingCount: UInt32 = 0
        let err = CGGetDisplaysWithPoint(cg, 1, &containingId, &matchingCount)
        if err == .success && matchingCount > 0 {
            displayStr = "\(containingId)"
        }
    }

    // 4. Outer edge check (within 2 px)
    let activeDisplays = fetchActiveDisplays()
    let outerSegments = computeOuterEdges(displayBounds: activeDisplays.map { $0.bounds })
    let isOuterEdge = cgPoint != nil ? isPointWithinOuterEdge(point: cgPoint!, segments: outerSegments, tolerance: 2.0) : false
    let outerEdgeStr = isOuterEdge ? "true" : "false"

    // 5. Idle seconds since mouseMoved
    let idleSec = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved)
    let idleSecStr = String(format: "%.2f", idleSec)

    // 6. Cursor visibility
    let cursorVisStr = CGCursorIsVisible().boolValue ? "true" : "false"

    // 7. Frontmost bundle id
    let frontmostStr = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"

    // Check whether to print:
    // "one line per sample only when a field other than time and idle seconds changed, or at least every 5 s"
    let signature = "\(cgX)\t\(cgY)\t\(nsX)\t\(nsY)\t\(displayStr)\t\(outerEdgeStr)\t\(cursorVisStr)\t\(frontmostStr)"
    let timeSinceLastPrint = lastPrintedMs >= 0 ? (elapsedMs - lastPrintedMs) : Int64.max
    let shouldPrint = (lastPrintedMs < 0) || (signature != lastPrintedSig) || (timeSinceLastPrint >= 5000)

    if shouldPrint {
        print("\(elapsedMs)\t\(cgX)\t\(cgY)\t\(nsX)\t\(nsY)\t\(displayStr)\t\(outerEdgeStr)\t\(idleSecStr)\t\(cursorVisStr)\t\(frontmostStr)")
        fflush(stdout)
        lastPrintedMs = elapsedMs
        lastPrintedSig = signature
    }

    if elapsedNs >= totalDurationNs {
        break
    }

    let sleepNs = intervalMs * 1_000_000
    let remainingNs = totalDurationNs > elapsedNs ? (totalDurationNs - elapsedNs) : 0
    let actualSleepNs = min(sleepNs, remainingNs)
    if actualSleepNs > 0 {
        usleep(useconds_t(actualSleepNs / 1_000))
    } else {
        break
    }
}
