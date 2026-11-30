APPDIR ?= $(HOME)/Applications
AGENTDIR ?= $(HOME)/Library/LaunchAgents
LAUNCHCTL ?= launchctl
CODESIGN_IDENTITY ?=
BOOTOUT_WAIT_TRIES ?= 50
SWIFT_BUILD_FLAGS ?=
SECURITY ?= security
CODESIGN ?= codesign
OPENSSL ?= /usr/bin/openssl
PGREP ?= /usr/bin/pgrep
KILL ?= kill
STRAY_WAIT_TRIES ?= 50
SIGNING_NAME ?= HoverFocus Local Signing

export APPDIR AGENTDIR LAUNCHCTL CODESIGN_IDENTITY BOOTOUT_WAIT_TRIES SECURITY CODESIGN OPENSSL PGREP KILL STRAY_WAIT_TRIES SIGNING_NAME

.PHONY: all build selftest icon bundle install uninstall clean signing-identity

all: build

build:
	swift build -c release $(SWIFT_BUILD_FLAGS)

selftest:
	swift run hoverfocus-selftest

icon:
	mkdir -p build/AppIcon.iconset
	swift packaging/render_icon.swift build/AppIcon.iconset
	iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns

bundle: build icon
	rm -rf build/HoverFocus.app
	mkdir -p build/HoverFocus.app/Contents/MacOS
	mkdir -p build/HoverFocus.app/Contents/Resources
	cp .build/release/hoverfocus build/HoverFocus.app/Contents/MacOS/hoverfocus
	cp packaging/Info.plist build/HoverFocus.app/Contents/Info.plist
	cp build/AppIcon.icns build/HoverFocus.app/Contents/Resources/AppIcon.icns
	@id="$$CODESIGN_IDENTITY"; \
	if [ -z "$$id" ]; then \
		out=$$("$$SECURITY" find-identity -p codesigning); rc=$$?; \
		if [ "$$rc" -ne 0 ]; then \
			echo "hoverfocus: could not list signing identities (security exit $$rc)." >&2; \
			rm -rf build/HoverFocus.app; rm -f build/.codesign-identity; exit 1; \
		fi; \
		if printf '%s\n' "$$out" | grep -Fq "\"$$SIGNING_NAME\""; then \
			id="$$SIGNING_NAME"; \
		else \
			if [ -d "$$APPDIR/HoverFocus.app" ] && "$$CODESIGN" -dvv "$$APPDIR/HoverFocus.app" 2>&1 | grep -Fxq "Authority=$$SIGNING_NAME"; then \
				echo "hoverfocus: the installed HoverFocus.app is signed by \"$$SIGNING_NAME\" but that identity was not found; refusing to build ad-hoc (it would drop the Accessibility grant). Run make signing-identity at this Mac's keyboard, or pass CODESIGN_IDENTITY=- to build ad-hoc on purpose." >&2; \
				rm -rf build/HoverFocus.app; rm -f build/.codesign-identity; exit 1; \
			fi; \
			id="-"; \
		fi; \
	fi; \
	if [ "$$id" = "-" ]; then \
		echo "hoverfocus: signing with ad-hoc (-)"; \
	else \
		echo "hoverfocus: signing with \"$$id\". If macOS asks for your login password to let codesign use a key named \"id\", enter it and choose Always Allow; later installs then sign without asking."; \
	fi; \
	rm -f build/.codesign-identity; \
	if ! "$$CODESIGN" --force --sign "$$id" build/HoverFocus.app; then \
		rm -rf build/HoverFocus.app; \
		if [ "$$id" = "-" ]; then \
			echo "hoverfocus: ad-hoc signing failed." >&2; \
		else \
			echo "hoverfocus: signing with \"$$id\" failed. If this is an SSH session, the login Keychain is probably locked: run make install at this Mac's keyboard, or build ad-hoc with make install CODESIGN_IDENTITY=- (HoverFocus then needs its Accessibility permission granted again)." >&2; \
		fi; \
		exit 1; \
	fi; \
	echo "$$id" > build/.codesign-identity

install: bundle
	@if [ -z "$$APPDIR" ] || [ -z "$$AGENTDIR" ]; then \
		echo "APPDIR and AGENTDIR must not be empty" >&2; exit 1; \
	fi
	mkdir -p "$$APPDIR" "$$AGENTDIR"
	rm -rf "$$APPDIR/HoverFocus.app"
	cp -R build/HoverFocus.app "$$APPDIR/HoverFocus.app"
	cp packaging/com.wilddog64.hoverfocus.plist.tmpl "$$AGENTDIR/com.wilddog64.hoverfocus.plist"
	plutil -replace ProgramArguments -array "$$AGENTDIR/com.wilddog64.hoverfocus.plist"
	plutil -insert ProgramArguments.0 -string "$$APPDIR/HoverFocus.app/Contents/MacOS/hoverfocus" "$$AGENTDIR/com.wilddog64.hoverfocus.plist"
	@id=$$(cat build/.codesign-identity 2>/dev/null || echo "$$CODESIGN_IDENTITY"); \
	if [ "$$id" = "-" ]; then \
		echo "hoverfocus: ad-hoc signed build. If the menu shows \"Needs Accessibility permission\" although HoverFocus is enabled"; \
		echo "in System Settings, reset the old grant and grant again:"; \
		echo "  tccutil reset Accessibility com.wilddog64.hoverfocus"; \
		echo "then enable HoverFocus in System Settings > Privacy & Security > Accessibility."; \
		echo "run \"make signing-identity\" once at this Mac's keyboard so later builds keep the grant."; \
	fi
	@handle_strays() { \
		mode="$$1"; agent_output="$$2"; agent_pid=""; quit_count=0; \
		if [ "$$mode" = "quit" ] && [ -n "$$agent_output" ]; then agent_pid=$$(printf '%s\n' "$$agent_output" | awk '/^\tpid = [0-9]+$$/ { print $$3; exit }'); fi; \
		pids=$$("$$PGREP" -x -U "$$(id -u)" hoverfocus); list_rc=$$?; \
		if [ "$$list_rc" -eq 1 ]; then return 0; fi; \
		if [ "$$list_rc" -ne 0 ]; then echo "hoverfocus: could not list running HoverFocus processes (pgrep rc $$list_rc); not loading the new build." >&2; return 1; fi; \
		if [ "$$mode" = "warn" ]; then for pid in $$pids; do echo "hoverfocus: a HoverFocus that launchd did not start (pid $$pid) is still running the old build; quit it, then load the agent with the commands below." >&2; done; return 0; fi; \
		for pid in $$pids; do \
			[ -n "$$agent_pid" ] && [ "$$pid" = "$$agent_pid" ] && continue; \
			"$$KILL" -TERM "$$pid" || true; \
			tries=0; alive=1; \
			while [ "$$tries" -lt "$$STRAY_WAIT_TRIES" ]; do \
				if ! "$$KILL" -0 "$$pid" 2>/dev/null; then alive=0; break; fi; \
				tries=$$((tries + 1)); sleep 0.1; \
			done; \
			if [ "$$alive" -eq 1 ]; then echo "hoverfocus: a HoverFocus that launchd did not start (pid $$pid) did not quit; quit it from its menu bar icon, then run make install again." >&2; return 1; fi; \
			echo "hoverfocus: quit a HoverFocus that launchd did not start (pid $$pid) so the new build can run."; quit_count=$$((quit_count + 1)); \
		done; \
	}; \
	mgr=$$("$$LAUNCHCTL" managername 2>/dev/null || true); \
	if [ "$$mgr" != "Aqua" ]; then \
		if agent_output=$$("$$LAUNCHCTL" print gui/$$(id -u)/com.wilddog64.hoverfocus 2>/dev/null); then \
			if ! handle_strays quit "$$agent_output"; then exit 1; fi; \
			if "$$LAUNCHCTL" kickstart -k gui/$$(id -u)/com.wilddog64.hoverfocus; then \
				echo "hoverfocus: restarted the running agent from this session (launchctl kickstart); no sudo needed."; \
				exit 0; \
			else \
				rc=$$?; \
				if [ "$$quit_count" -gt 0 ]; then echo "hoverfocus: no HoverFocus is running now (the old copy was quit and the agent did not restart)." >&2; fi; \
				echo "hoverfocus: launchctl kickstart failed (rc $$rc)." >&2; \
			fi; \
		else handle_strays warn ""; fi; \
		echo "hoverfocus: not a GUI login session (launchctl managername: $$mgr); files are installed but the agent is not loaded." >&2; \
		echo "To load it from this session, run:" >&2; \
		echo "  sudo launchctl asuser $$(id -u) launchctl bootout gui/$$(id -u)/com.wilddog64.hoverfocus" >&2; \
		echo "  sudo launchctl asuser $$(id -u) launchctl bootstrap gui/$$(id -u) '$$AGENTDIR/com.wilddog64.hoverfocus.plist'" >&2; \
		exit 0; \
	fi; \
	"$$LAUNCHCTL" bootout gui/$$(id -u)/com.wilddog64.hoverfocus 2>/dev/null || true; \
	tries=0; \
	loaded=1; \
	while [ "$$tries" -lt "$$BOOTOUT_WAIT_TRIES" ]; do \
		if ! "$$LAUNCHCTL" print gui/$$(id -u)/com.wilddog64.hoverfocus >/dev/null 2>&1; then \
			loaded=0; \
			break; \
		fi; \
		tries=$$((tries + 1)); \
		sleep 0.1; \
	done; \
	if [ "$$loaded" -eq 1 ]; then \
		echo "hoverfocus: agent still loaded after bootout; not bootstrapping" >&2; \
		exit 1; \
	fi; \
	if ! handle_strays quit ""; then exit 1; fi; \
	"$$LAUNCHCTL" bootstrap gui/$$(id -u) "$$AGENTDIR/com.wilddog64.hoverfocus.plist"

uninstall:
	@if [ -z "$$APPDIR" ] || [ -z "$$AGENTDIR" ]; then \
		echo "APPDIR and AGENTDIR must not be empty" >&2; exit 1; \
	fi
	@mgr=$$("$$LAUNCHCTL" managername 2>/dev/null || true); \
	if [ "$$mgr" != "Aqua" ]; then \
		echo "hoverfocus: not a GUI login session (launchctl managername: $$mgr); files are removed but the agent is not unloaded." >&2; \
		echo "To unload it from this session, run:" >&2; \
		echo "  sudo launchctl asuser $$(id -u) launchctl bootout gui/$$(id -u)/com.wilddog64.hoverfocus" >&2; \
	else \
		"$$LAUNCHCTL" bootout gui/$$(id -u)/com.wilddog64.hoverfocus 2>/dev/null || true; \
	fi
	rm -f "$$AGENTDIR/com.wilddog64.hoverfocus.plist"
	rm -rf "$$APPDIR/HoverFocus.app"

signing-identity:
	packaging/signing-identity.sh

clean:
	rm -rf build .build
