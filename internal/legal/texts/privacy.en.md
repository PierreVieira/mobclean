---
title: Privacy policy
updated: 2026-12-18
---

> **In short**
>
> - The app and the command work on your Mac. They send us nothing: no usage data, no crash reports, no list of what you have.
> - They talk to GitHub, with your own sign-in, to learn which pull requests merged and to look for updates.
> - This site counts visits without cookies.
> - mobclean is open source, so you can check all of this in the code.

## Who we are {#who}

mobclean is a free, open source tool by **PI Software LTDA** (Quartel Enterprise, “we”), who answers for the data described here. This policy covers the mobclean app, the `mobclean` command and the mobclean.app website. It follows Brazil's General Data Protection Law (Law 13,709/2018, the LGPD).

## What stays on your Mac {#mac}

To find what can go, mobclean reads your project folders, git worktrees, emulators, simulators, build caches and the list of running processes. The results stay on your Mac. So does what it saves:

- **History:** what each clean removed, in `~/Library/Application Support/mobclean`.
- **Saved work:** uncommitted changes of a worktree it removed, as a commit in your own repository, under `refs/mobclean`.
- **Settings** of the app, such as your project folders.
- **GitHub token**, only if you sign in with the browser: in your Mac's Keychain.

## What goes over the internet {#network}

- **GitHub:** mobclean asks for the state of your repositories' pull requests, through the GitHub CLI you are signed in to or the token you gave it. The app's own sign-in only asks to read pull requests.
- **Your git remotes:** before a scan it runs `git fetch`, as you would, on the repositories you chose.
- **Updates:** the app downloads its list of versions, and new versions, from GitHub. You turn the automatic check off in Settings.
- **These texts:** when you open this policy or the terms in the app or the command, it asks mobclean.app for the current version. Offline, it shows the last version it downloaded, or the one it came with.

GitHub handles those requests under its own privacy statement, and each git host under its own. We don't see them. mobclean.app sees only what any website sees in a request, described next.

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

Deleting the app and the folder `~/Library/Application Support/mobclean` erases the history. The app's settings let you stop using the GitHub sign-in, and you can revoke it on GitHub at any time. The work saved under `refs/mobclean` is in your repositories and is yours to delete. To erase the site's choices, clear its data in your browser.

## Your rights {#rights}

Under the LGPD (art. 18), you can ask whether we handle your data, see it, correct it, have it deleted, object to its use, and complain to Brazil's National Data Protection Authority (ANPD). Unless you wrote to us, we keep nothing that says who you are, so we may not be able to find data about you.

## Changes and contact {#contact}

When this policy changes, we update the date at the top. Every earlier version stays in the site's public history on GitHub.

Questions about this policy or requests about your data: [quare.software@gmail.com](mailto:quare.software@gmail.com). For bugs and ideas, [open an issue on GitHub](https://github.com/PierreVieira/mobclean/issues), which is public: don't put personal data in it.
