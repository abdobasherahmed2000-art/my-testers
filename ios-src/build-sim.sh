set -e
command -v xcodegen >/dev/null || brew install xcodegen
xcodegen generate
xcodebuild -project SMCHelper.xcodeproj -target SMCHelperUPA -configuration Release -sdk iphonesimulator -arch arm64 SYMROOT="$PWD/build" CODE_SIGNING_ALLOWED=NO build
