# something
`something` is fuzzy finder for macOS, inspired by the speed of [Everything](https://www.voidtools.com/support/everything/). It achieves near typing speed performance (in most cases), while having a very low memory footprint. 

# Raycast extension
`something` can currently only be used as a Raycast extension. *TODO: Add link, once the extension is live*

The extension connects to the `something-daemon` that can be installed with homebrew as shown in [here](https://github.com/StoyanMalinin/homebrew-tap#something-daemon).

<p align="center">
  <img src="raycast/metadata/correct-search.png" alt="Search with a correct query" width="49%">
  <img src="raycast/metadata/typo-search.png" alt="Search with a typo in the query" width="49%">
</p>

# Security
Installing software from the Internet is scary! Especially when you give it full disk access. Luckily, you don't have to trust me too much.

The daemon can be installed from source. Auditing the source code of `something-daemon` should be relatively easy, as you don't have to fully understand it. Here are the recommended steps:
- Audit the build files [build.zig](https://github.com/StoyanMalinin/something/blob/master/build.zig) and [build.zig.zon](https://github.com/StoyanMalinin/something/blob/master/build.zig.zon)
- Audit [daemon.zig](https://github.com/StoyanMalinin/something/blob/master/src/daemon.zig) file. Notice that after it does a few things, it starts running in a sandbox mode.
- Audit the sandbox setup in [sandbox.zig](https://github.com/StoyanMalinin/something/blob/master/src/sandbox.zig). You can read more about how this works [here](https://www.unix.com/man_page/osx/3/sandbox_init/). The TLDR is that from that point on, the daemon has no disk write access, no network outbound traffic capability and only has network inbound traffic access on unix sockets. I understand that the feature being **deprecated** is not great, but this is the best fit I have found so far.