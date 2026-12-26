set positional-arguments

# List the commands
default:
    @just --list

# Build the app into dist/ (without a version, it's a local build)
build *version:
    ./build.sh "$@"

# Run the offline tests, or real downloads with `just test live [cases]`
test *args:
    ./test.sh "$@"

# Test, build, sign and publish a version (add --dry-run to skip publishing)
release version *flags:
    ./release.sh "$@"

# Download the bundled programs into vendor/
fetch-tools:
    scripts/fetch-tools.sh
