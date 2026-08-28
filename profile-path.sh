# Installed as /etc/profile.d/10-devc-path.sh
#
# A login shell sources /etc/profile, which overwrites PATH wholesale and
# discards everything the image ENV added -- so `bash -lc cargo ...` would fail
# with "command not found" even though `docker exec cargo ...` works. Put it
# back. Idempotent, because the image ENV may already have set it.

# .elan/bin is here for Lean, which is not in the image but is a one-line
# install away; the -d guard means a directory nobody installed is skipped
# rather than left dangling on the PATH.
for _d in /opt/venv/bin /usr/local/share/npm-global/bin "$HOME/.local/bin" \
         "$HOME/go/bin" "$HOME/.cargo/bin" "$HOME/.elan/bin" /usr/lib/ccache; do
    [ -d "$_d" ] || continue
    case ":$PATH:" in
        *":$_d:"*) ;;
        *) PATH="$_d:$PATH" ;;
    esac
done

# Debian keeps sbin off the PATH for non-root users. In a container the dev
# user is the administrator, and ip/tcpdump/ifconfig/route all live there.
# Appended, so /usr/bin still wins for anything that exists in both.
for _d in /usr/sbin /sbin; do
    case ":$PATH:" in
        *":$_d:"*) ;;
        *) PATH="$PATH:$_d" ;;
    esac
done

unset _d
export PATH

# Blanking UV_EXCLUDE_NEWER in .env is the documented way to turn the Python
# release-age window off, but uv treats an empty string as a parse error rather
# than as unset, so every uv command would fail. Unset it instead.
if [ -z "${UV_EXCLUDE_NEWER:-}" ]; then unset UV_EXCLUDE_NEWER; fi
