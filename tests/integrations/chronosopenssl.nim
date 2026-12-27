## Merenda's Chronos fork must supply its OpenSSL HTTP client.
when defined(features.merenda.chronos):
  import std/[os, tempfiles, unittest]
  import chronos/apps/http/httpclient
  import merenda/services/urlassets

  static:
    doAssert httpclient.sigilsChronosOpenSSL

  suite "Chronos OpenSSL integration":
    test "Merenda uses the OpenSSL-backed Chronos HTTP client":
      let root = createTempDir("merenda-openssl-", "")
      let loader = newUrlAssetLoader("merenda-openssl-test", cacheDirectory = root)
      defer:
        loader.close()
        removeDir(root)
      check httpclient.sigilsChronosOpenSSL
      check not loader.isNil
