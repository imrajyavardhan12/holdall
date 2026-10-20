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
- Name the `.webloc` after the page title (with its extension hidden, as browsers save links) and give it a file
  icon, so the picture shows on the shelf and in Finder or any other app after the link is dragged out. The icon
  is chosen by `LinkArtwork`, because a small logo stretched across a tile looks worse than no picture:
  - the page's preview image (`og:image`, `twitter:image`) if it is at least 200 px on its short side and no
    longer than 4:1, fitted into the square icon without stretching;
  - otherwise the site icon (at least 32 px) as a badge on the system link icon, so links from different sites
    stay distinguishable;
  - otherwise the plain link icon.

  Quick Look can't tell a preview from a badge, so the kind is recorded on the file in an extended attribute
  (`CustomIconKind`). Previews are drawn like photos, badges like icons.
- Bound each request at 6 s; on timeout or failure, fall back to the host-named link file with no preview.
- The fetch is user-visible and can be turned off: **Show Link Previews** (on by default).

## Security

Pages choose the image and icon URLs, and servers choose redirects, so preview fetching is treated as
untrusted (fixed after a security review of the first implementation):

- **No local-network requests (SSRF).** `NetworkPolicy` admits only `http`/`https` URLs whose host is a
  public address. It rejects `localhost`, `.local`/`.lan`/`.internal`-style names and single-label hosts.
  - IPv4 uses a deny-list of the IANA special-purpose ranges that are not globally reachable: loopback,
    private, link-local, CGNAT, benchmarking, documentation, the deprecated 6to4 relay `192.88.99.0/24`,
    multicast and reserved.
  - IPv6 uses an allow-list: only global unicast `2000::/3` can be public, minus the IETF protocol block
    `2001::/23` (which includes Teredo), 6to4 `2002::/16` and the documentation prefixes. Everything else
    (unique local, link-local, site-local, discard, IPv4-compatible, multicast, unallocated) is rejected
    without being listed, so newly assigned special ranges fail closed. IPv4-mapped and well-known NAT64
    addresses are judged by the IPv4 address they carry, so previews keep working on DNS64 networks.
    6to4 and Teredo are rejected outright because they tunnel to an IPv4 address that may be private.

  Host names are also **resolved before connecting**, and every **redirect** is checked the same way, so
  names that point at private addresses and numeric tricks such as `0x7f.1` are caught. This applies to the
  dropped page itself as well: links to local-network pages are saved without a preview.
- **Bounded memory.** `BoundedDownloader` cancels a transfer when a declared `Content-Length` exceeds the
  limit, or as soon as the streamed body does (4 MB page, 8 MB image), instead of buffering it first.
- **No ambient state.** One ephemeral session per request: no cookies, cache or stored credentials.
- **Connected peers are re-checked (DNS rebinding).** A name can resolve to a public address for the check
  and to a private one for the connection. After each transfer, `BoundedDownloader` reads the address every
  hop actually reached from `URLSessionTaskMetrics` and discards the response unless all of them are public.
  Missing metrics count as a failure. Proxied hops are exempt: the proxy resolves the name, and its own
  address is often private.

- **Displayed addresses are the link's own.** The list shows the address a link file opens, never one learned
  from fetching it. Addresses are shown with percent escapes decoded unless that would produce invisible
  characters (controls, direction overrides, zero-width marks); those stay encoded. So does a host or path with
  escaped delimiters (`trusted.com%23ä.evil.com` would otherwise read, or re-parse, as `trusted.com`; `%2E%2E`
  as `..`), a path that would show punctuation or symbols beyond ASCII (lookalikes such as `∕..∕`), and a path
  that doesn't decode. Internationalized hosts appear in their ASCII form (`xn--…`), as
  browsers show lookalikes; bracketed hosts keep their brackets (`[::1]`, and `[paypal.com]` isn't shown as
  `paypal.com`); ports other than http(s)'s default are shown, so `trusted.com:8443` doesn't pass for the usual
  service.
- **Downloaded images are measured before they are decoded.** Previews and site icons whose headers claim more
  than 50 megapixels are refused, and accepted ones are decoded straight to at most 1,024 pixels
  on the long side (`LinkArtwork.decode`), so a small file claiming huge dimensions can't exhaust memory.

Residual risk: a rebinding race can still deliver one GET request (no cookies or credentials) to a device on
the local network. Its response is discarded, so nothing from the local network reaches the shelf.

Alternatives considered: pinning the connection to the checked address would close the race, but URLSession
can't connect to a chosen IP while keeping the original Host header, SNI and certificate validation. Doing so
means owning an HTTP and TLS client on `Network.framework`, which brings more risk than one blind GET.

## Consequences

- Holdall makes network requests only for links the user explicitly drops, and only when previews are on. No
  analytics or other traffic.
- A dropped link appears after its metadata arrives (measured 1.7 s for a YouTube video page) instead of instantly;
  the shelf shows a loading state meanwhile.

## Rejected: showing where short links lead

Tried and removed (October 2026). A `t.co` or `bit.ly` link says nothing about its target, so the list showed the
site the link redirected to. Every rule for picking that site could be forged by someone controlling a hop:

- the final address: a site can send Holdall's request (recognisable by its headers) somewhere other than a
  browser's, or a cookie-consent page intervenes;
- the first site after a shortener: a trusted site's open redirect (`google.com/url?q=…`) puts its name on a link
  that opens somewhere else;
- only well-known shorteners: several let a link's owner route browsers or devices differently, and any could add
  that later.

A shown name the link's owner can choose is worse than showing the shortener, so the list shows the address the
link file opens. Destinations recorded on link files by builds that had the feature are ignored.
