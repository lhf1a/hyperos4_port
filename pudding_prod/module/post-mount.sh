#!/system/bin/sh
# Retry only if a parent mount replaced one of our two files.
exec /system/bin/sh "$(dirname "$0")/post-fs-data.sh"
