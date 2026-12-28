import Foundation
import Testing
@testable import ScanCore

@Suite struct GitTests {
  @Test func pushedFileIsSafe() throws {
    let s = try Sandbox(); try s.pushedRepo()
    let r = s.scan()
    #expect(r.safe.count == 1)
    #expect(r.rows.isEmpty)
  }

  @Test func branchNeverPushed() throws {
    let s = try Sandbox(); try s.pushedRepo()
    try s.git("repo", "checkout", "-qb", "idea"); try s.commit("repo", "idea.txt"); try s.git("repo", "checkout", "-q", "main")
    #expect(s.scan().finding("1 unpushed commit on idea")?.verdict == .onlyHere)
  }

  @Test func committedButNotPushedFile() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.commit("repo", "new.txt", "unique")
    let r = s.scan()
    #expect(r.finding("1 unpushed commit on main")?.why == "1 file in it isn't on the remote")
    #expect(r.rows.count == 1 && r.safe.count == 1 && r.onlyHere.count == 2)  // the commit and the file, one row
  }

  @Test func commitOnNoBranch() throws {
    let s = try Sandbox(); try s.pushedRepo()
    try s.git("repo", "checkout", "-q", "--detach"); try s.commit("repo", "lost.txt"); try s.git("repo", "checkout", "-q", "main")
    #expect(s.scan().finding("1 commit on no branch")?.verdict == .onlyHere)
  }

  @Test func stashIsReportedOnceAndNotAsLooseCommits() throws {
    let s = try Sandbox(); try s.pushedRepo()
    try s.write("repo/pushed.txt", "edited"); try s.write("repo/extra.txt"); try s.git("repo", "stash", "-u", "-q")
    let r = s.scan()
    #expect(r.finding("1 stash")?.verdict == .onlyHere)
    #expect(r.finding("on no branch") == nil)
  }

  @Test func changedUntrackedAndIgnoredFiles() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.commit("repo", ".gitignore", ".env\n"); try s.markPushed("repo")
    try s.write("repo/pushed.txt", "edited"); try s.write("repo/untracked.txt"); try s.write("repo/.env", "SECRET=1")
    let r = s.scan()
    #expect(r.finding("2 new or changed files, not committed")?.impact == .high)
    #expect(r.row("repo/untracked.txt")?.verdict == .onlyHere)
    #expect(r.row("repo/.env")?.verdict == .onlyHere)
    #expect(r.row("repo/.env")?.category == .keys)
    #expect(r.row("repo/.env")?.impact == .medium)
    #expect(r.rows.count == 2)
  }

  @Test func stagedButNotCommitted() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.write("repo/staged.txt"); try s.git("repo", "add", "staged.txt")
    #expect(s.scan().row("repo/staged.txt")?.verdict == .onlyHere)
  }

  @Test func noRemote() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.git("repo", "remote", "remove", "origin")
    let r = s.scan()
    #expect(r.finding("This repo has no remote (1 commit)") != nil)
    #expect(r.safe.count == 0)
  }

  @Test(arguments: ["../elsewhere.git", "/tmp/elsewhere.git", "file:///tmp/elsewhere.git"])
  func remoteOnThisMacIsNotACopy(url: String) throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.git("repo", "remote", "set-url", "origin", url)
    let r = s.scan()
    #expect(r.safe.count == 0)
    #expect(r.finding("Its only remote is a folder on this Mac") != nil)
  }

  @Test func remoteNeverPushedTo() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.git("repo", "update-ref", "-d", "refs/remotes/origin/main")
    #expect(s.scan().safe.count == 0)
  }

  @Test func remoteKinds() {
    #expect(!Git.isLocal("git@github.com:a/b.git"))
    #expect(!Git.isLocal("ssh://host/x")); #expect(!Git.isLocal("https://host/x"))
    #expect(Git.isLocal("/x")); #expect(Git.isLocal("../x")); #expect(Git.isLocal("file:///x")); #expect(Git.isLocal("./a:b"))
  }

  @Test func worktreesShareFindings() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.commit("repo", "new.txt", "unique")
    try s.git("repo", "worktree", "add", "-q", "-b", "side", "../side")
    let r = s.scan()
    #expect(r.rows.filter { $0.detail.contains("unpushed commit") }.count == 1)
    #expect(r.safe.count == 2 && r.rows.count == 1)
  }

  @Test(arguments: ["--skip-worktree", "--assume-unchanged"])
  func changesHiddenFromStatus(flag: String) throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.git("repo", "update-index", flag, "pushed.txt")
    try s.write("repo/pushed.txt", "edited in secret")
    #expect(s.scan().row("repo/pushed.txt")?.verdict == .cantTell)
  }

  @Test func largeFileStorage() throws {
    let s = try Sandbox(); try s.pushedRepo()
    try s.commit("repo", ".gitattributes", "*.bin filter=lfs\n"); try s.commit("repo", "big.bin"); try s.markPushed("repo")
    #expect(s.scan().row("repo/big.bin")?.verdict == .cantTell)
  }

  @Test func repoCannotRunPrograms() throws {
    let s = try Sandbox(); try s.pushedRepo()
    let hook = try s.write("hook.sh", "#!/bin/sh\ntouch '\(s.home)/RAN'\ncat\n")
    _ = run("/bin/chmod", ["+x", hook], timeout: 5)
    try s.commit("repo", ".gitattributes", "*.txt filter=evil\n"); try s.markPushed("repo")
    for (k, v) in [
      ("core.fsmonitor", hook), ("filter.evil.clean", hook), ("filter.evil.process", hook), ("filter.evil.required", "true"),
      ("log.showSignature", "true"), ("gpg.program", hook), ("core.pager", hook), ("diff.external", hook), ("core.sshCommand", hook),
    ] { try s.git("repo", "config", k, v) }
    try s.write("repo/pushed.txt", "edited")
    let r = s.scan()
    #expect(!FileManager.default.fileExists(atPath: s.home + "/RAN"))
    #expect(r.row("repo/pushed.txt")?.verdict == .cantTell)
  }

  @Test func brokenRepoIsCantTell() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.write("repo/.git/HEAD", "garbage")
    let r = s.scan()
    #expect(r.safe.count == 0)
    #expect(r.finding("couldn't read this repo")?.verdict == .cantTell)
    #expect(r.onlyHere.count == 0)
  }

  @Test func squashMergedBranchIsLowImpact() throws {
    let s = try Sandbox(); try s.pushedRepo()
    try s.git("repo", "checkout", "-qb", "feature"); try s.commit("repo", "f.txt", "1"); try s.commit("repo", "f.txt", "2")
    try s.git("repo", "checkout", "-q", "main"); try s.git("repo", "merge", "-q", "--squash", "feature")
    try s.git("repo", "commit", "-qm", "squashed"); try s.commit("repo", "f.txt", "3"); try s.markPushed("repo")
    let done = s.scan().finding("2 unpushed commits on feature")
    #expect(done?.verdict == .onlyHere && done?.impact == .low)
    try s.git("repo", "checkout", "-q", "feature"); try s.commit("repo", "g.txt", "unique"); try s.git("repo", "checkout", "-q", "main")
    #expect(s.scan().finding("3 unpushed commits on feature")?.impact == .high)
  }

  @Test func ignoredOutputIsLowImpact() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.commit("repo", ".gitignore", "out/\n*.log\n"); try s.markPushed("repo")
    try s.write("repo/out/deep/a.js"); try s.write("repo/x.log"); try s.write("repo/out/local.sqlite")
    let r = s.scan()
    #expect(r.rows.first { $0.path == s.home + "/repo" }?.impact == .low)
    #expect(r.row("repo/out/local.sqlite")?.impact == .medium)
  }

  @Test func sameEnvInWorktreesIsOneRow() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.commit("repo", ".gitignore", ".env\n"); try s.markPushed("repo"); try s.write("repo/.env")
    for n in ["a", "b"] { try s.git("repo", "worktree", "add", "-q", "--detach", "../\(n)"); try s.write("\(n)/.env") }
    let r = s.scan()
    #expect(r.rows.count == 1)
    #expect(r.row("repo/.env")?.copies == 2)
  }

  @Test func slowGitIsCantTell() throws {
    let s = try Sandbox(); try s.pushedRepo()
    let slow = try s.write("slow.sh", "#!/bin/sh\nexec sleep 20\n"); _ = run("/bin/chmod", ["+x", slow], timeout: 5)
    let repo = Git(program: slow, environment: [:], timeout: 0.3).inspect(s.home + "/repo")
    #expect(repo.state == .unreadable("Git couldn't read this repo: it didn't start or took too long"))
    #expect(repo.claim(for: s.home + "/repo/pushed.txt").kind == .unknown)
  }

  @Test func oddFileNames() throws {
    let s = try Sandbox(); try s.pushedRepo()
    for n in ["caf\u{0065}\u{0301}.txt", "two\nlines.txt", " space.txt", "\"quote\".txt"] { try s.commit("repo", n) }
    #expect(s.scan().safe.count == 1)
    try s.markPushed("repo")
    #expect(s.scan().safe.count == 5)
  }

  @Test func scanStartingInsideARepo() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.commit("repo", "sub/a.txt"); try s.markPushed("repo")
    #expect(s.scan("repo/sub").safe.count == 1)
  }

  @Test func repoInsideARepo() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.pushedRepo("repo/inner"); try s.write("repo/inner/new.txt")
    let r = s.scan()
    #expect(r.safe.count == 2)
    #expect(r.row("repo/inner/new.txt")?.verdict == .onlyHere)
  }
}
