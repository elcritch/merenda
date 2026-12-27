--path:
  "../../src"

# Without the Atlas chronos feature, HTTPS downloads use the stdlib client,
# which needs the separate ssl define. Chronos selects its own TLS library.
when not defined(features.merenda.chronos):
  --define:
    ssl
