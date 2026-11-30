## Value types for layout solver bounds and failed solve diagnostics.

type
  LayoutSolveLimitKind* = enum
    lslNone
    lslViews
    lslConstraints
    lslCoefficients
    lslMemory
    lslTime

  LayoutSolveLimits* = object
    ## Bounds applied to one temporary constraint solve.
    ##
    ## A zero value disables an individual bound. The default limits are
    ## installed on every new view and can be replaced on a solve root.
    maxViews*: Natural
    maxConstraints*: Natural
    maxCoefficients*: Natural
    ## Projected sparse solver working-set bound; not an allocator sample.
    maxMemoryBytes*: Natural
    ## Cooperative deadline checked between solver operations.
    maxMilliseconds*: Natural

  LayoutSolveDiagnostic* = object
    ## Snapshot of a solve that was stopped before it could commit frames.
    failed*: bool
    limit*: LayoutSolveLimitKind
    views*: Natural
    constraints*: Natural
    coefficients*: Natural
    estimatedMemoryBytes*: Natural
    elapsedMilliseconds*: Natural
