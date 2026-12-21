---
title: Privacy policy
updated: 2026-12-20
---

> **In short**
>
> - The app and the command work on your Mac. They send us nothing: no usage data, no crash reports, no list of what you have.
> - They talk to GitHub, with your own sign-in, to learn which pull requests merged and to look for updates.
> - If you let an AI agent use mobclean, it can read what mobclean finds and what it did. That can go to the company that runs the agent's model.
> - This site counts visits without cookies.
> - mobclean is open source, so you can check all of this in the code.

## Who we are {#who}

mobclean is a free, open source tool by **PI Software LTDA** (Quartel Enterprise, “we”), who answers for the data described here. This policy covers the mobclean app, the `mobclean` command and the mobclean.app website. It follows Brazil's General Data Protection Law (Law 13,709/2018, the LGPD).

## What stays on your Mac {#mac}

To find what can go, mobclean reads your project folders, git worktrees, emulators, simulators, build caches and the list of running processes. The results stay on your Mac, and so does what it saves. The one exception is what an [AI agent you let use mobclean](/privacy#agents) reads.

mobclean saves:

- **History:** what each clean removed, what was brought back and what AI agents asked for, in `~/Library/Application Support/mobclean`.
- **Saved work:** uncommitted changes of a worktree it removed, as a commit in your own repository, under `refs/mobclean`.
- **Settings** of the app, such as your project folders.
- **AI agents:** the ones you connected, and copies of their settings, which can hold keys.
- **GitHub token**, only if you sign in with the browser: in your Mac's Keychain.

## What goes over the internet {#network}

- **GitHub:** mobclean asks for the state of your repositories' pull requests, through the GitHub CLI you are signed in to or the token you gave it. The app's own sign-in only asks to read pull requests.
- **Your git remotes:** before a scan it runs `git fetch`, as you would, on the repositories you chose.
- **Updates:** the app downloads its list of versions, and new versions, from GitHub. You turn the automatic check off in Settings.
- **These texts:** when you open this policy or the terms in the app or the command, it asks mobclean.app for the current version. Offline, it shows the last version it downloaded, or the one it came with.

GitHub handles those requests under its own privacy statement, and each git host under its own. We don't see them. mobclean.app sees only what any website sees in a request, described next.

## AI agents you connect {#agents}

AI agents, such as Claude Code, can use mobclean through a server that runs on your Mac, `mobclean mcp`. mobclean connects none on its own: you do it, in the app's Settings > Agents or in the agent's own settings. The server opens no network port, and mobclean still sends us nothing.

- **What an agent can read:** the results of its scans, with names, paths, branches, pull requests, sizes and reasons, and the whole history, with what other agents asked for. mobclean doesn't ask you each time.
- **Where that can go:** to the company that runs the agent's model, under that company's privacy policy. We don't see it and don't control it. The same goes for an agent that runs the `mobclean` command by itself.
- **Settings the app edits:** when you connect, update or disconnect an agent in the app, it changes only mobclean's lines in that agent's settings, and it shows you the lines before it adds them. The files are `~/.claude.json` (Claude Code), `~/.codex/config.toml` (Codex), `~/.gemini/config/mcp_config.json` (Antigravity) and `~/Library/Application Support/Claude/claude_desktop_config.json` (Claude Desktop). The app reads one when you ask to connect its agent and, while that agent is connected, when you open Settings > Agents. To tell which agents are on your Mac, it only checks whether their files, folders or apps exist.
- **Copies of those settings:** before it changes one of those files, the app saves a copy in `agent-settings-copies`, in mobclean's folder. A copy can hold keys that were in the file, so only your user on the Mac can read it. The app keeps the newest 5 of each agent, even after you disconnect it.
- **List of agents:** the agents you connected, your project folders and the prefixes of your devices' names, in `agents.json`, in the same folder.
- **Requests:** when an agent asks to remove something or bring it back, the history keeps which agent it was, how many items you were asked about and approved, and what went without asking. If you deny the request or don't answer in time, it keeps that too, with the names, paths and sizes of the items.
- **Remove without asking:** off by default. If you turn it on, connected agents can remove items that are safe to remove without asking you each time. Items for review, and bringing something back, always wait for you. The choice is only in the app's settings, and no tool mobclean gives an agent can change it. It doesn't limit an agent that can run commands on your Mac.

## This website {#site}

- **Visits:** we use Google Analytics (Firebase) to count visits and clicks, such as a download or a copied command. It runs with consent denied: it saves no cookies and doesn't recognize you when you come back. Google receives the page, the browser, the kind of device and the approximate country. We don't use it for advertising.
- **Speed:** Cloudflare, which hosts the site, measures visits and how fast the pages load, with a script of its own and no cookies. It receives the page, the one you came from, the browser, the loading times and the approximate country.
- **Your choices:** the language and the theme you pick are saved in your browser only.
- **Connection data:** Cloudflare also processes data such as the IP address to deliver the pages and protect them from attacks.

We rely on legitimate interest (LGPD, art. 7, IX) to count visits, measure how fast the pages load and keep the site safe. Google and Cloudflare may process this data outside Brazil, mostly in the United States, under the safeguards of article 33 of the LGPD. We don't sell data.

## If you write to us {#email}

We get your address and your message through Gmail, a Google service, and use them only to answer you and follow up what you asked. We keep them while we need them for that. Ask us and we delete them.

We rely on legitimate interest (LGPD, art. 7, IX) and, for requests about your data, on our legal obligation to answer them (art. 7, II). Google may keep this data outside Brazil, under the safeguards of article 33 of the LGPD.

## How to erase it {#erase}

Disconnect your agents in Settings > Agents first, so the app takes its lines out of their settings. If you set one up by hand, take them out yourself. Then deleting the app and the folder `~/Library/Application Support/mobclean` erases the history, the list of agents and the copies of their settings. To erase only a part:

- **History:** delete `history.jsonl` in that folder. The agents' requests go with it, and mobclean can no longer restore or recreate what it removed before.
- **Copies of agents' settings:** delete `agent-settings-copies` in that folder, after you disconnect your agents. Disconnecting one doesn't delete its copies, and it saves one more.
- **Remove without asking:** turn it off in Settings > Agents. To erase all of the app's settings, quit it and run `defaults delete io.github.pierrevieira.mobclean` in Terminal.
- **What an agent already read:** mobclean can't erase it. Ask the company that runs the agent's model.

The app's settings let you stop using the GitHub sign-in, and you can revoke it on GitHub at any time. The work saved under `refs/mobclean` is in your repositories and is yours to delete. To erase the site's choices, clear its data in your browser.

## Your rights {#rights}

Under the LGPD (art. 18), you can ask whether we handle your data, see it, correct it, have it deleted, object to its use, and complain to Brazil's National Data Protection Authority (ANPD). Unless you wrote to us, we keep nothing that says who you are, so we may not be able to find data about you.

## Changes and contact {#contact}

When this policy changes, we update the date at the top. Every earlier version stays in the site's public history on GitHub.

Questions about this policy or requests about your data: [quare.software@gmail.com](mailto:quare.software@gmail.com). For bugs and ideas, [open an issue on GitHub](https://github.com/PierreVieira/mobclean/issues), which is public: don't put personal data in it.
