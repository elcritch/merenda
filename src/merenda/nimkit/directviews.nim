## Experimental direct declarative views: retained widgets with owned MVC bindings.
## This API may change incompatibly and has no stability promise.
## `view.viewBody` composes actual views and owns component lifetimes.
import ./directviews/dsl
export dsl

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/directviews as wrapper
  export wrapper except
    newDirectView, newDirectViewSession, newBindingScope, resumeBindings, reuseChild,
    mountChild, interruptUpdate, finishUpdate, bindingScopeFor, bodyBindingScope
else:
  import ./directviews/[bindings, modelbindings, collectionrows]
  export bindings, modelbindings, collectionrows
