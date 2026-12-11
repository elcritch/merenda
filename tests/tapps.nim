## Tests for the applications under apps/.
import apps/[fixpoint, fixpointinteraction, readability]
import apps/yoggy/[devdocs, browser]

when defined(linux) or defined(bsd):
  import apps/source_install
