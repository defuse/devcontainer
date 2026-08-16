# Installed as /etc/profile.d/10-devc-path.sh
#
# A login shell sources /etc/profile, which overwrites PATH wholesale and
# discards everything the image ENV added -- so `bash -lc cargo ...` would fail
# with "command not found" even though `docker exec cargo ...` works. Put it
# back. Idempotent, because the image ENV may already have set it.

for _d in /usr/local/share/npm-global/bin "$HOME/.local/bin" "$HOME/go/bin" \
         "$HOME/.cargo/bin" /usr/lib/ccache; do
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
