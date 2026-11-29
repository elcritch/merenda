template composeBody*(receiver, context, body: untyped) =
  ## Finish a streamed body on normal exit, including an early return.
  block:
    let host = receiver
    let context = beginUpdate(host)
    try:
      body
    except CatchableError:
      interruptUpdate(context)
      raise
    finally:
      finishUpdate(context)
