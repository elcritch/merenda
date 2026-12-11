import std/unittest
import ../../packaging/install_local

suite "Source install desktop launcher":
  test "executable paths preserve spaces, percent signs, quotes and backslashes":
    check desktopExec("/home/A B/100%/fixpoint") == "\"/home/A B/100%%/fixpoint\""
    check desktopExec("/home/\"A\"\\B/$docs/yoggy") ==
      "\"/home/\\\\\"A\\\\\"\\\\\\\\B/\\\\$docs/yoggy\""
