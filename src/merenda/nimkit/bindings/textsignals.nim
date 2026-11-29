## The native widget emits these signals through its underlying Sigils agent.
import sigils/[core, selectors]

type TextFieldSignalSource = DynamicAgent
include ../text/private/textfieldevents
