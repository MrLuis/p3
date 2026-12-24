# elide-violations.sh PROGRAM: the last line it writes for each of 1 to 9.
for i in 1 2 3 4 5 6 7 8 9; do
  "$1" $i 2>&1 | tail -1
done
