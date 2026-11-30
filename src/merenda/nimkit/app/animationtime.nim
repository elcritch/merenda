from std/times import Duration, initDuration

func ms*(milliseconds: SomeInteger): Duration =
  initDuration(milliseconds = milliseconds.int64)
