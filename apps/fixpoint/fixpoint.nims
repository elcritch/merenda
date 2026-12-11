--path:
  "../../src"

# Without the Atlas chronos feature, HTTPS downloads use the stdlib client,
# which needs OpenSSL. Chronos builds use BearSSL instead.
when not defined(features.merenda.chronos):
  --define:
    ssl
