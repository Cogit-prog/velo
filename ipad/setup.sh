#!/bin/zsh
# Set up iPad mode: ./ipad/setup.sh          (iPhone: ./ipad/setup.sh --iphone)
#   1. builds and installs the helper that lets this Mac see and tap your iPad (WebDriverAgent, Apache-2.0)
#   2. builds and installs the Velo iPad app, so you can talk to Velo on the iPad itself (needs Tailscale; skip with --hand-only)
#   --simulator: only try the app on Apple's virtual iPad on this Mac. No cable, no Apple ID, no Tailscale.
# With a free Apple ID both stop working after 7 days: run this again. Nothing here leaves your own devices.
set -e
set -o pipefail
cd "$(dirname "$0")"
KIND=iPad; HAND=; SIM=; for a in "$@"; do case $a in --iphone) KIND=iPhone;; --hand-only) HAND=1;; --simulator) SIM=1;; *) print -u2 "Unknown option: $a"; exit 1;; esac; done
V=${VELO_HOME:-~/.velo}; CACHE=${VELO_CACHE:-~/Library/Caches/velo_ipad}; mkdir -p $V $CACHE; umask 077
WDA_VER=16.17.7; WDA_SHA=2ba01a2f6dc7eb83cd1c865c84702131f0d643905871d65b7f6e3488926fa509
die() { print -u2 "\n✗ $1"; exit 1 }

# Xcode (the full app, at least as new as the iPad's iPadOS)
if [[ -n $VELO_XCODE ]]; then export DEVELOPER_DIR=$VELO_XCODE/Contents/Developer; else export DEVELOPER_DIR=$(xcode-select -p 2>/dev/null || true); fi
[[ $DEVELOPER_DIR == *.app/* ]] || die "Install Xcode from the App Store, open it once, then run: sudo xcode-select -s /Applications/Xcode.app\n  (or set VELO_XCODE=/path/to/Xcode.app)"

if [[ -n $SIM ]]; then   # the app on a virtual device, talking to Velo on this Mac
  U=${VELO_SIM:-$(KIND=$KIND xcrun simctl list devices available -j | xcrun python3 -I -c '
import json, os, sys
d = [x for r, l in sorted(json.load(sys.stdin)["devices"].items()) if "iOS" in r for x in l if x["name"].startswith(os.environ["KIND"])]
d.sort(key=lambda x: x["state"] == "Booted")
print(d[-1]["udid"] if d else "")')}
  [[ -n $U ]] || die "No virtual $KIND found. Open Xcode > Settings > Components and add an iOS simulator."
  [[ -s $V/remote_token ]] || openssl rand -hex 32 > $V/remote_token
  chmod 600 $V/remote_token; X=$(mktemp -t velo).xcconfig; trap 'rm -f $X' EXIT
  printf 'VELO_APP_ID = app.velo.preview\nVELO_HOST = 127.0.0.1:%s\nVELO_KEY = %s\n' ${VELO_PORT:-8799} $(<$V/remote_token) > $X
  print "Starting the virtual $KIND ..."
  xcrun simctl boot $U 2>/dev/null || true; xcrun simctl bootstatus $U >/dev/null
  [[ -n $VELO_SIM ]] || open -a Simulator
  print "Building the Velo $KIND app ..."
  xcrun xcodebuild -project Velo.xcodeproj -target Velo -configuration Release -sdk iphonesimulator -xcconfig $X CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES ARCHS=$(uname -m) SYMROOT=$CACHE/simapp OBJROOT=$CACHE/simapp/obj build > $CACHE/simapp.log 2>&1 || { grep -E "error:" $CACHE/simapp.log | sort -u | head -6 || true; die "Build failed. Full log: $CACHE/simapp.log" }
  print "Installing it ..."
  xcrun simctl install $U $CACHE/simapp/Release-iphonesimulator/Velo.app
  sleep 2; xcrun simctl launch $U app.velo.preview >/dev/null
  print "✓ Velo is on the virtual $KIND. Keep Velo open on this Mac: the app is its remote control."
  exit 0
fi

TEAM=${VELO_TEAM:-$(defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null | grep -oE 'teamID = "?[A-Z0-9]+' | head -1 | grep -oE '[A-Z0-9]+$' || true)}
[[ -n $TEAM ]] || die "Sign in to Xcode first: Xcode > Settings > Accounts > + > Apple ID (a free one is fine)."

J=$(mktemp -t velo); X=$(mktemp -t velo).xcconfig; trap 'rm -f $J $X' EXIT
xcrun devicectl list devices --json-output $J >/dev/null 2>&1 || die "Could not list devices."
UDID=${VELO_IPAD:-$(KIND=$KIND xcrun python3 -I -c '
import json, os, sys
d = [x for x in json.load(open(sys.argv[1]))["result"]["devices"] if x.get("hardwareProperties", {}).get("deviceType") == os.environ["KIND"] and x["hardwareProperties"].get("reality") == "physical"]
d.sort(key=lambda x: x.get("connectionProperties", {}).get("transportType") is None)
print(d[0]["hardwareProperties"]["udid"] if d else "")' $J)}
[[ -n $UDID ]] || die "No $KIND found. Plug it in, unlock it, tap Trust This Computer, and turn on Settings > Privacy & Security > Developer Mode."

# App IDs must be unique worldwide, so make a random one for you and keep it
[[ -s $V/ipad_id ]] || print "app.velo.x$(openssl rand -hex 5)" > $V/ipad_id
ID=$(<$V/ipad_id); APP=${VELO_APP_ID:-$ID.app}; WDA_ID=${VELO_WDA_ID:-$ID.WebDriverAgentRunner}

xc() {   # xc <log name> <xcodebuild arguments>
  local log=$CACHE/$1.log; shift
  xcrun xcodebuild "$@" -allowProvisioningUpdates > $log 2>&1 || { grep -E "error:|No profiles|No Account" $log | sed "s/$TEAM/<team>/g" | sort -u | head -6 || true; die "Build failed. Full log: $log" }
}
put() {  # put <app>
  xcrun devicectl device install app --device $UDID "$1" > $CACHE/install.log 2>&1 && return
  grep -q "maximum number of installed apps" $CACHE/install.log && die "A free Apple ID allows three developer apps per device and yours are used up. Delete one on the $KIND and run this again."
  grep -iE "error|reason" $CACHE/install.log | head -4 || true; die "Install failed. Unlock the $KIND and keep it connected."
}
ends() { security cms -D -i "$1/embedded.mobileprovision" 2>/dev/null | plutil -extract ExpirationDate raw - }

# Xcode reuses an old 7-day profile until it runs out. Drop the ones for these two apps so each run gives a full week.
for f in ~/Library/Developer/Xcode/UserData/Provisioning\ Profiles/*.mobileprovision(N); do
  n=$(security cms -D -i $f 2>/dev/null | plutil -extract Entitlements.application-identifier raw - 2>/dev/null || true)
  [[ $n == *.$APP || $n == *.$WDA_ID || $n == *.$WDA_ID.xctrunner ]] && rm -f $f
done

W=$CACHE/wda-$WDA_VER
if [[ ! -d $W/package ]]; then
  print "Downloading WebDriverAgent $WDA_VER ..."
  rm -rf $W; mkdir -p $W
  curl -fsSL -o $W/w.tgz https://registry.npmjs.org/appium-webdriveragent/-/appium-webdriveragent-$WDA_VER.tgz
  [[ $(shasum -a 256 $W/w.tgz | cut -d' ' -f1) == $WDA_SHA ]] || { rm -rf $W; die "The download does not match the expected checksum." }
  tar xzf $W/w.tgz -C $W && rm $W/w.tgz
fi
sed -i '' -E "s/(PRODUCT_BUNDLE_IDENTIFIER = )[^;]*WebDriverAgentRunner[^;]*;/\1$WDA_ID;/; s/(PRODUCT_BUNDLE_IDENTIFIER = )[^;]*WebDriverAgentLib;/\1$ID.WebDriverAgentLib;/" $W/package/WebDriverAgent.xcodeproj/project.pbxproj
print "Building the $KIND helper (a few minutes the first time) ..."
xc wda build-for-testing -project $W/package/WebDriverAgent.xcodeproj -scheme WebDriverAgentRunner -destination "id=$UDID" -derivedDataPath $CACHE/wda-build DEVELOPMENT_TEAM=$TEAM CODE_SIGN_STYLE=Automatic
R=$CACHE/wda-build/Build/Products/Debug-iphoneos/WebDriverAgentRunner-Runner.app
put $R
print "✓ $KIND helper installed (works until $(ends $R))"
[[ -n $HAND ]] && { print "Now tell Velo on your Mac: \"open Safari on my $KIND\""; exit 0 }

# The iPad app reaches your Mac through your own Tailscale network. Velo itself listens on this Mac only (127.0.0.1).
TS=$(command -v tailscale || true); [[ -n $TS ]] || TS=/Applications/Tailscale.app/Contents/MacOS/Tailscale
[[ -x $TS ]] || { print "Tailscale is not installed, so the $KIND app was skipped. You can already say \"open Safari on my $KIND\" to your Mac."; exit 0 }
ts() { $TS ${VELO_TS_SOCKET:+--socket=$VELO_TS_SOCKET} "$@" }
IP=$(ts ip -4 2>/dev/null | head -1 || true); [[ -n $IP ]] || die "Turn on Tailscale on this Mac (and on the $KIND), then run this again."
[[ -s $V/remote_token ]] || openssl rand -hex 32 > $V/remote_token
print $APP > $V/ipad_app_id; chmod 600 $V/remote_token $V/ipad_app_id $V/ipad_id
# Pass port 8799 of your tailnet to Velo, unless it already gets through
if ! curl -s -m 4 -o /dev/null http://$IP:8799/state; then ts serve --bg --tcp 8799 tcp://127.0.0.1:8799 || die "Could not share the port inside your Tailscale network."; fi
printf 'DEVELOPMENT_TEAM = %s\nVELO_APP_ID = %s\nVELO_HOST = %s:8799\nVELO_KEY = %s\n' $TEAM $APP $IP $(<$V/remote_token) > $X
print "Building the Velo $KIND app ..."
xc app -project Velo.xcodeproj -target Velo -configuration Release -sdk iphoneos -xcconfig $X SYMROOT=$CACHE/app OBJROOT=$CACHE/app/obj build
A=$CACHE/app/Release-iphoneos/Velo.app; put $A
print "✓ Velo $KIND app installed (works until $(ends $A))"
print "Restart Velo on your Mac, then open Velo on the $KIND. First time: Settings > General > VPN & Device Management > trust your Apple ID."
