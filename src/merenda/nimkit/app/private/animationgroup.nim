template animationGroup*(
    duration: Duration = initDuration(milliseconds = 250),
    curve: AnimationCurve = acLinear,
    body: untyped,
): ParallelAnimationGroup =
  block:
    discard beginAnimationTransaction(duration, curve)
    try:
      body
      commitAnimationTransaction()
    except:
      discard cancelAnimationTransaction()
      raise
