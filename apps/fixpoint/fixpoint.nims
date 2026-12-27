--path:
  "../../src"

# Without the Atlas chronos feature, HTTPS downloads use the stdlib client,
# which needs the separate ssl define. Chronos uses OpenSSL through its fork.
when not defined(features.merenda.chronos):
  --define:
    ssl
