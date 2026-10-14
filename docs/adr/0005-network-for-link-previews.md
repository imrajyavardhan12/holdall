# 5. Network access for link previews

Status: accepted (2026-10-14). Amends ADR 0002, which deferred `network.client` until sharing features.

## Context

A dropped web link used to become a `.webloc` named after its host, shown with a generic icon. Users expect
the shelf to show what the link is, as Messages and Mail link cards do: the page title and a preview image.
That metadata is only available by fetching the page.

## Decision

- Add the `com.apple.security.network.client` entitlement (outgoing connections only; no server).
- Fetch metadata with our own small fetcher (`LinkPreviewFetcher` + `LinkMetadataParser`): one ephemeral
  `URLSession` GET for the page (no cookies or cache; at most 4 MB), parse `<title>` and Open Graph / Twitter
  card tags from the head, then download one image (`og:image`, else the site icon; at most 8 MB).
- LinkPresentation was tried first and rejected: `LPMetadataProvider` fails with
  `LPError.metadataFetchNotAllowed` (code 5) for this menu-bar app, and activating the app to satisfy it would
  steal focus during a drag.
- Name the `.webloc` after the page title and set the preview image as its file icon. The preview then shows on the
  shelf and in Finder or any other app after the link is dragged out.
- Bound each request at 6 s; on timeout or failure, fall back to the host-named link file with no preview.
- The fetch is user-visible and can be turned off: **Show Link Previews** (on by default).

## Security

Pages choose the image and icon URLs, and servers choose redirects, so preview fetching is treated as
untrusted (fixed after a security review of the first implementation):

- **No local-network requests (SSRF).** `NetworkPolicy` admits only `http`/`https` URLs whose host is a
  public address. It rejects loopback, private, link-local, CGNAT, multicast and reserved ranges (IPv4 and
  IPv6, including IPv4-mapped and NAT64 forms), `localhost`, `.local`/`.lan`/`.internal`-style names and
  single-label hosts. Each host is also **resolved before connecting**, and every **redirect** is checked
  the same way, so names that point at private addresses and numeric tricks such as `0x7f.1` are caught.
  This applies to the dropped page itself as well: links to local-network pages are saved without a preview.
- **Bounded memory.** `BoundedDownloader` cancels a transfer when a declared `Content-Length` exceeds the
  limit, or as soon as the streamed body does (4 MB page, 8 MB image), instead of buffering it first.
- **No ambient state.** One ephemeral session per request: no cookies, cache or stored credentials.

Residual risk: DNS rebinding between the pre-connect check and the connection itself is not prevented. The
impact is limited to a GET whose response is only parsed for preview tags and never sent anywhere.

## Consequences

- Holdall makes network requests only for links the user explicitly drops, and only when previews are on. No
  analytics or other traffic.
- A dropped link appears after its metadata arrives (measured 1.7 s for a YouTube video page) instead of instantly;
  the shelf shows a loading state meanwhile.
