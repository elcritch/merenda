## Verify the TLS implementation used by the Chronos HTTP client.
when defined(features.merenda.chronos):
  import std/[os, tempfiles, unittest]
  import chronos/apps/http/httpclient
  import merenda/services/urlassets

  static:
    when defined(windows) or defined(chronosBearSSL):
      doAssert not declared(httpclient.sigilsChronosOpenSSL)
    else:
      doAssert httpclient.sigilsChronosOpenSSL

  suite "Chronos TLS integration":
    test "Merenda initializes the Chronos URL asset loader":
      let root = createTempDir("merenda-chronos-tls-", "")
      let loader = newUrlAssetLoader("merenda-chronos-tls-test", cacheDirectory = root)
      defer:
        loader.close()
        removeDir(root)
      check not loader.isNil
