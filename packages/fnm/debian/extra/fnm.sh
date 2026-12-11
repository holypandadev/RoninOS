# fnm: the Node.js of the current project or the default one; the first node installs the latest LTS.
if command -v fnm >/dev/null 2>&1; then
    eval "$(fnm env --use-on-cd --shell bash)"
    export PATH="$PATH:/usr/lib/fnm/first-use"
fi
