# Something

Something is a fuzzy file finder extension, similar to [Everything](https://www.voidtools.com/support/everything/) for Windows. It achieves near typing speed performance (in most cases), while having a very low memory footprint.

<p align="center">
  <img src="metadata/correct-search.png" alt="Search with a correct query" width="49%">
  <img src="metadata/typo-search.png" alt="Search with a typo in the query" width="49%">
</p>

# Installing
Before installing the extension, you should install the `something-daemon`. You need [Homebrew](https://brew.sh) for that:
```bash
brew update
brew tap StoyanMalinin/tap
brew install something-daemon
```

```bash
brew services start something-daemon # recommended if you want it to start on startup
```

Once you start the daemon, allow access in all dialogs (if you want these folders indexed) and optionally navigate to **System settings > Privacy & Security > Full Disk Access > something-daemon**.

The daemon does not write to disk (except for initially creating the configuration file) and does not send any external internet traffic. More info on the security of the daemon [here](https://github.com/StoyanMalinin/something#security).

# Configuration
You can also configure which paths are *included* and which are *excluded* in the index with the configuration command. You can also change the amount of files listed. Just type **Configure search**!

<p align="center">
  <img src="metadata/configure-search.png" alt="Search with a correct query" width="49%">
</p>

**Note:** While the daemon is heavily optimized, it might still become too slow if you add to much stuff to index or you request to many search results.

# Updating the daemon
Over time new features could be added to the extension, so your daemon could become outdated. You should update and restart it like this:

```bash
brew update
brew upgrade StoyanMalinin/tap/something-daemon
```

Restarting it can either be using `brew services` or manual (just like installation).
```bash
brew services restart StoyanMalinin/tap/something-daemon # recommended
```

Note that you **must** re-add the disk permissions.