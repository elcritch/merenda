## Experimental direct declarative views: retained widgets with owned MVC bindings.
## This API may change incompatibly and has no stability promise.
## `view.viewBody` composes actual views and owns component lifetimes.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/directviews as wrapper
  from merenda/nimkit/bindings/viewbindings import
    bindTextField, bindValue, bindSigilValue
  export bindTextField, bindValue, bindSigilValue
  export wrapper except
    reuseChild, mountChild, interruptUpdate, finishUpdate, bindingScopeFor,
    bodyBindingScope, setDirectAction, setDirectChange, bindDirectValue, bindDirectText
else:
  import ./directviews/[actiondsl, bindings, collectionrows, modelbindings, runtime]
  export actiondsl, bindings, collectionrows, modelbindings
  export runtime except
    reuseChild, mountChild, interruptUpdate, finishUpdate, bindingScopeFor,
    bodyBindingScope
