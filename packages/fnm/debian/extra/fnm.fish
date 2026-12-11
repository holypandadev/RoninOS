# fnm: the Node.js of the current project or the default one; the first node installs the latest LTS.
if command -q fnm
    fnm env --use-on-cd --shell fish | source
    set -gx PATH $PATH /usr/lib/fnm/first-use
end
