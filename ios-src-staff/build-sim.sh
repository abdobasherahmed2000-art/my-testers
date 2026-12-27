set -e
command -v xcodegen >/dev/null || brew install xcodegen
xcodegen generate
xcodebuild -project SMCHelper.xcodeproj -target SMCHelper -configuration Release -sdk iphonesimulator -arch arm64 SYMROOT="$PWD/build" CODE_SIGNING_ALLOWED=NO build
