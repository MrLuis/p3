# stamp.py old FILE: sets the file's time far in the past;
# stamp.py same FILE: fails if it was written since;
# stamp.py new FILE: fails if it was not.
import os, sys
cmd, path = sys.argv[1], sys.argv[2]
OLD = 1000000000
if cmd == "old":
    os.utime(path, (OLD, OLD))
elif cmd == "same" and os.stat(path).st_mtime != OLD:
    sys.exit("%s was written" % path)
elif cmd == "new" and os.stat(path).st_mtime == OLD:
    sys.exit("%s was not written" % path)
