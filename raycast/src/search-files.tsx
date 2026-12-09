import { Action, ActionPanel, Icon, LaunchType, List, launchCommand, Keyboard } from "@raycast/api";
import { basename, dirname } from "node:path";
import { useEffect, useState } from "react";
import {
  DaemonStatus,
  DaemonVersionError,
  Match,
  describe,
  getStatus,
  isConnectionError,
  search,
  tildify,
} from "./daemon";
import { SetupHelp, UpgradeHelp } from "./setup-help";
import { WarningsSection, hasWarnings } from "./warnings";

const searchIcon = "search-icon.png";
const configureIcon = "config-search-icon.png";

const configureAction = (
  <Action
    title="Configure Search…"
    icon={configureIcon}
    shortcut={{ modifiers: ["cmd", "shift"], key: "," }}
    onAction={() => launchCommand({ name: "configure", type: LaunchType.UserInitiated })}
  />
);

function formatLatency(ms: number): string {
  return `${ms < 10 ? ms.toFixed(1) : Math.round(ms)} ms`;
}

export default function Command() {
  const [text, setText] = useState("");
  const [matches, setMatches] = useState<Match[]>([]);
  const [error, setError] = useState<string>();
  const [unreachable, setUnreachable] = useState(false);
  // Set when the daemon runs but is too old to talk to; cleared by a search that works
  const [oldMessage, setOldMessage] = useState<string>();
  const [isLoading, setIsLoading] = useState(false);
  // What the daemon said about itself last: its version and what it could not index
  const [status, setStatus] = useState<DaemonStatus>();
  // Round trip of the query on screen: connect, search, and every result read back
  const [latencyMs, setLatencyMs] = useState<number>();

  // Warnings show before the first query too
  useEffect(() => {
    getStatus()
      .then(setStatus)
      .catch((e) => {
        if (e instanceof DaemonVersionError) setOldMessage(describe(e));
      });
  }, []);

  useEffect(() => {
    if (text.trim() === "") {
      setMatches([]);
      setError(undefined);
      setUnreachable(false);
      setLatencyMs(undefined);
      return;
    }
    // A newer keystroke cancels the query still in flight
    const controller = new AbortController();
    setIsLoading(true);
    const start = performance.now();
    search(text, controller.signal)
      .then(({ matches: m, status: daemonStatus }) => {
        setLatencyMs(performance.now() - start);
        setStatus(daemonStatus);
        setMatches(m);
        setError(undefined);
        setUnreachable(false);
        setOldMessage(undefined);
      })
      .catch((e) => {
        if (controller.signal.aborted) return;
        setOldMessage(e instanceof DaemonVersionError ? describe(e) : undefined);
        setUnreachable(isConnectionError(e));
        setError(describe(e));
      })
      .finally(() => {
        if (!controller.signal.aborted) setIsLoading(false);
      });
    return () => controller.abort();
  }, [text]);

  return (
    <List
      isLoading={isLoading}
      filtering={false}
      onSearchTextChange={setText}
      searchBarPlaceholder="Fuzzy search files…"
    >
      {oldMessage ? (
        <UpgradeHelp message={oldMessage} />
      ) : unreachable ? (
        <SetupHelp />
      ) : error ? (
        <List.EmptyView icon={Icon.ExclamationMark} title="Can't reach something-daemon" description={error} />
      ) : text.trim() === "" ? (
        <Empty status={status} title="Type to search every indexed file" />
      ) : matches.length === 0 && latencyMs !== undefined ? (
        <Empty status={status} title="No matches" description={formatLatency(latencyMs)} />
      ) : (
        <>
          <WarningsSection status={status} />
          <List.Section
            title={`${matches.length} ${matches.length === 1 ? "match" : "matches"}`}
            subtitle={latencyMs === undefined ? undefined : formatLatency(latencyMs)}
          >
            {matches.map((m) => (
              <MatchItem key={m.path} match={m} />
            ))}
          </List.Section>
        </>
      )}
    </List>
  );
}

function MatchItem({ match }: { match: Match }) {
  const isDir = match.path.endsWith("/");
  const path = isDir && match.path.length > 1 ? match.path.slice(0, -1) : match.path;
  return (
    <List.Item
      title={basename(path) || path}
      subtitle={tildify(dirname(path))}
      icon={{ fileIcon: path }}
      accessories={[{ text: String(match.score), tooltip: "Match score" }]}
      quickLook={{ path }}
      actions={
        <ActionPanel>
          <Action.Open title="Open" target={path} />
          <Action.ShowInFinder path={path} />
          <Action.OpenWith path={path} />
          <Action.ToggleQuickLook shortcut={Keyboard.Shortcut.Common.ToggleQuickLook} />
          <Action.CopyToClipboard title="Copy Path" content={path} shortcut={Keyboard.Shortcut.Common.Copy} />
          <Action.CopyToClipboard
            title="Copy Name"
            content={basename(path)}
            shortcut={{ modifiers: ["cmd", "shift"], key: "n" }}
          />
          {configureAction}
        </ActionPanel>
      }
    />
  );
}

/**
 * An empty list. An EmptyView only shows while there are no rows at all, so when there are
 * warnings to show they come first, followed by a plain row saying what the view would.
 */
function Empty({ status, title, description }: { status?: DaemonStatus; title: string; description?: string }) {
  if (!hasWarnings(status)) {
    return (
      <List.EmptyView
        icon={searchIcon}
        title={title}
        description={description}
        actions={<ActionPanel>{configureAction}</ActionPanel>}
      />
    );
  }
  return (
    <>
      <WarningsSection status={status} />
      <List.Section>
        <List.Item
          icon={searchIcon}
          title={title}
          subtitle={description}
          actions={<ActionPanel>{configureAction}</ActionPanel>}
        />
      </List.Section>
    </>
  );
}
