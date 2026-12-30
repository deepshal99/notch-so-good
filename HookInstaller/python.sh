# Finds a python3 that really runs (sourced by the installers).
#
# A Mac without Apple's Command Line Tools still has /usr/bin/python3, but it's
# a stand-in that only opens an "install the tools?" window. Hooks that call it
# would open that window on every event, so stop here instead.
PYTHON=$(command -v python3 || true)
if [ -z "$PYTHON" ] || { [ "$PYTHON" = /usr/bin/python3 ] && ! /usr/bin/xcode-select -p >/dev/null 2>&1; }; then
    echo "Error: this needs Apple's Command Line Tools. Run: xcode-select --install"
    exit 3
fi
