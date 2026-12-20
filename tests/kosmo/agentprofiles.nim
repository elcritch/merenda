import std/[os, tempfiles, unittest]
import merenda/services/agentsessions/[profiles, types]
import merenda/services/remote/sshconfig

suite "Agent profiles":
  test "configured client folders in the home become named profiles":
    let home = createTempDir("kosmo agent profiles ", "")
    defer:
      removeDir(home)
    for (folder, marker) in [
      (".codex", "config.toml"),
      (".codex-personal", "auth.json"),
      (".codex-Archive", "sessions"),
      (".claude", "projects"),
      (".claude-work", "settings.json"),
      (".claude-server-commander", "config.json"),
    ]:
      createDir(home / folder)
      if marker == "projects" or marker == "sessions":
        createDir(home / folder / marker)
      else:
        writeFile(home / folder / marker, "")
    createDir(home / ".codex-empty")
    createDir(home / ".codexextra" / "sessions")
    writeFile(home / ".codex-file", "")

    var names: seq[string]
    for profile in agentProfiles(apCodex, home, current = home / ".codex"):
      names.add profile.name
      check profile.provider == apCodex
    check names == @["Default", "Archive", "personal"]

    let claude = agentProfiles(apClaude, home, current = home / ".claude-work")
    check claude.len == 2
    check claude[0].name == "Default" and claude[0].directory == home / ".claude"
    check claude[1].name == "work" and claude[1].directory == home / ".claude-work"

    # An overridden folder elsewhere is listed first, even without a configuration.
    let elsewhere = home / "accounts" / "codex-team"
    createDir(elsewhere)
    let profiles = agentProfiles(apCodex, home, current = elsewhere)
    check profiles[0].directory == elsewhere and profiles[0].name == "codex-team"
    check profiles.len == 4

  test "SSH host discovery reads literal aliases and follows includes without executing configuration":
    let home = createTempDir("kosmo-ssh-", "")
    defer:
      removeDir(home)
    let folder = home / ".ssh"
    check configuredSshHosts(home).len == 0
    createDir(folder / "hosts")
    writeFile(
      folder / "config",
      """
# Host disabled
  hOsT = work "builder" *.example !dev -bad worker? # skip me
  HostName real.example
  ProxyCommand ssh jump
  Include hosts/*.conf missing.conf
  Match exec "false"
  Host *
""",
    )
    writeFile(folder / "hosts/a.conf", "Host WORK sandbox\nInclude config\n")
    writeFile(folder / "hosts/ignored", "Host unused\n")
    check configuredSshHosts(home) == @["builder", "sandbox", "work"]
