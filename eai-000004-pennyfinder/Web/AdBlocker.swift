import Foundation
import WebKit

/// Keeps advertising out of PennyCentral's pages in the app's browser tab.
///
/// The app opens PennyCentral in a web view to read its Penny List and Clearance Finder. The
/// page brings its adverts with it: banners, video players, and "auto ads" that open over the
/// page. In a tab nobody is looking at they are wasted loads, and in the Browser sheet they
/// cover the page the user came to see. This turns them off with WebKit's own content-blocker
/// rules (`WKContentRuleList`, the mechanism Safari content blockers use):
///
/// - requests from a PennyCentral page to advertising hosts are not made;
/// - the empty boxes those adverts would have filled are hidden.
///
/// What it leaves alone, on purpose:
/// - PennyCentral's own files, whatever they are (the rules are third-party only);
/// - the retailers' sites, which get no rules at all;
/// - anything a site uses to check for a human (Cloudflare's challenge, a captcha). Those are
///   not adverts, and the app never works around a human check: it stops and tells the user.
///
/// The web view keeps its ordinary identity. Nothing here changes what the site is told
/// about the visitor.
enum AdBlocker {
    /// The Stores tab's "Block ads on PennyCentral" switch. On unless turned off.
    static let settingKey = "blockPennyCentralAds"

    static var isOn: Bool {
        UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true
    }

    /// Bumped whenever the rules change, so the compiled list is rebuilt.
    static let identifier = "centseeker-pennycentral-ads-4"
    private static let retired = ["centseeker-pennycentral-ads-1", "centseeker-pennycentral-ads-2", "centseeker-pennycentral-ads-3"]

    /// The pages the rules apply to.
    static let pageDomain = "*pennycentral.com"

    /// Advertising hosts: ad servers, exchanges, header-bidding endpoints, the identity
    /// syncs those use, and video-ad players. A request from a PennyCentral page to one of
    /// these, or to any subdomain of one, is not made. The site's own hosts and its
    /// visitor statistics are not on the list.
    static let adHosts: [String] = [
        // Google's ad stack (AdSense, Ad Manager, auto ads and vignettes).
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "adservice.google.com",
        "googletagservices.com", "2mdn.net", "fundingchoicesmessages.google.com", "adtrafficquality.google",
        "imasdk.googleapis.com",
        // Mediavine, which runs PennyCentral's adverts (read off its pages, December 2026):
        // its loader and wrapper, its bidding gateway, the "Grow" widget, and the script
        // that puts adverts back for visitors who block them.
        "mediavine.com", "scriptwrapper.com", "ccgateway.net", "grow.me", "btloader.com", "ad-delivery.net",
        // Other ad-management networks that sites like this one use.
        "adthrive.com", "raptive.com", "cafemedia.com", "ezoic.net", "ezoic.com", "ezojs.com",
        "ezodn.com", "monumetric.com", "pub.network", "freestar.com", "nitropay.com", "playwire.com",
        "intergient.com", "snigelweb.com", "setupad.net", "adpushup.com", "hadronid.net", "journeymv.com",
        // Exchanges and header bidding.
        "amazon-adsystem.com", "adnxs.com", "adsrvr.org", "rubiconproject.com", "pubmatic.com", "openx.net",
        "casalemedia.com", "indexww.com", "criteo.com", "criteo.net", "3lift.com", "triplelift.com",
        "sharethrough.com", "33across.com", "gumgum.com", "lijit.com", "sovrn.com", "media.net", "yieldmo.com",
        "smartadserver.com", "bidswitch.net", "adform.net", "teads.tv", "kargo.com", "onetag-sys.com",
        "improvedigital.com", "rhythmone.com", "undertone.com", "emxdgt.com", "contextweb.com", "pulsepoint.com",
        "advertising.com", "adtechus.com", "ads.yahoo.com", "spotxchange.com", "spotx.tv",
        "springserve.com", "smaato.net", "inmobi.com", "mgid.com", "revcontent.com", "taboola.com", "outbrain.com",
        "zemanta.com", "nativo.com", "ntv.io", "postrelease.com", "adroll.com", "ad.gt", "id5-sync.com",
        "liadm.com", "rlcdn.com", "crwdcntrl.net", "bluekai.com", "tapad.com", "agkn.com", "demdex.net",
        "everesttech.net", "turn.com", "mathtag.com", "simpli.fi", "stackadapt.com", "a-mo.net", "aniview.com",
        "minutemedia-prebid.com", "richaudience.com", "seedtag.com", "adkernel.com", "adingo.jp", "bidr.io",
        "creativecdn.com", "dotomi.com", "krxd.net", "omnitagjs.com", "openweb.bid", "prebid.org", "pbstck.com",
        "serverbid.com", "sitescout.com", "tremorhub.com", "telaria.com", "unrulymedia.com", "videohub.tv",
        "yieldlab.net", "zeotap.com", "360yield.com", "4dex.io", "adsafeprotected.com", "moatads.com",
        "doubleverify.com", "adlightning.com", "confiant-integrations.net", "browsiprod.com",
        // Seen on PennyCentral's pages with the above: more exchanges and identity syncs.
        "the-ozone-project.com", "openxcdn.net", "intentiq.com", "uidapi.com", "optable.co", "opecloud.com",
        "alocdn.com", "pghub.io", "receptivity.io", "scope3.com", "usbrowserspeed.com", "rapidedge.io",
        // Video-ad players.
        "primis.tech", "sekindo.com", "vidazoo.com", "connatix.com", "cnx.io", "ex.co", "playbuzz.com",
        "anyclip.com", "humix.com", "vidoomy.com", "selectmedia.asia", "brid.tv",
    ]

    /// Boxes an advert would have filled. Each selector names an advertising element by the
    /// vendor's own id, class or attribute; none is a guess at "anything with ad in its name",
    /// which would hide parts of the page that are not adverts.
    static let hiddenSelectors: [String] = [
        // Mediavine's units on PennyCentral: in-content boxes, the sidebar rails, the banner
        // stuck to the bottom of the window and the video player that floats over the page.
        ".mv-ad-box", ".adunitwrapper", ".adunit", ".mv-empty-wrapper", "[class^='mv-rail-']",
        "#universalPlayer_wrapper", "#universalPlayer", ".universalPlayer_wrapper", ".adhesion_wrapper",
        "[id^='adhesion_']", ".mv-ad-report-button", "[class^='mv-uvp-']",
        // Other vendors' units, by their own names.
        "ins.adsbygoogle", ".adsbygoogle", ".google-auto-placed", "[id^='google_ads_iframe']", "[id^='div-gpt-ad']",
        "[data-google-query-id]", "[data-ad-slot]", "[data-ad-client]", "iframe[src*='doubleclick.net']",
        "iframe[src*='googlesyndication.com']", "#google_vignette", ".adthrive-ad", "[id^='AdThrive_']",
        ".ezoic-ad", "[id^='ezoic-pub-ad']", ".raptive-ad",
        "[id^='fs-sticky']", "[id^='freestar']", ".pw-tag", "[id^='pw-oop']", "[id^='primis']", ".vdo_ai",
        "[id^='nitro-']", ".snigel-adhesive", "[id^='adngin-']", "[class^='ad-slot']", "[class*=' ad-slot']",
        "[id^='ad-slot']", "[aria-label='Advertisement']", "[aria-label='advertisement']",
    ]

    /// The rules, as the JSON WebKit compiles.
    static func rulesJSON() -> String {
        var rules: [[String: Any]] = []
        for host in adHosts {
            let escaped = host.replacing(".", with: "\\.")
            rules.append([
                // The host itself or any subdomain of it, on any port.
                "trigger": [
                    "url-filter": "^https?://([^/:]*\\.)?\(escaped)[/:]",
                    "load-type": ["third-party"],
                    "if-domain": [pageDomain],
                ] as [String: Any],
                "action": ["type": "block"],
            ])
        }
        rules.append([
            "trigger": ["url-filter": ".*", "if-domain": [pageDomain]] as [String: Any],
            "action": ["type": "css-display-none", "selector": hiddenSelectors.joined(separator: ", ")],
        ])
        let data = (try? JSONSerialization.data(withJSONObject: rules)) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The compiled rules. WebKit keeps the compiled form on disk under the identifier, so
    /// this compiles once per version of the rules and is a lookup afterwards.
    @MainActor
    static func ruleList() async -> WKContentRuleList? {
        guard let store = WKContentRuleListStore.default() else { return nil }
        if let held = try? await store.contentRuleList(forIdentifier: identifier) { return held }
        for old in retired { try? await store.removeContentRuleList(forIdentifier: old) }
        do {
            return try await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: rulesJSON())
        } catch {
            #if DEBUG
            print("PF_ADBLOCK rules failed to compile: \(error.localizedDescription)")
            #endif
            return nil
        }
    }

    /// Hosts the rules must never name: the product photos on PennyCentral's pages come from
    /// Home Depot's image host, and a human check is not an advert. The checks hold the
    /// list to this.
    static let neverBlocked = ["pennycentral.com", "thdstatic.com", "homedepot.com", "lowes.com",
                               "challenges.cloudflare.com", "hcaptcha.com", "recaptcha.net", "gstatic.com"]

    /// Whether a host is one of the advertising hosts, or a subdomain of one. The rules do
    /// this matching inside WebKit; this is the same test in Swift, for the checks.
    static func isAdHost(_ host: String) -> Bool {
        let host = host.lowercased()
        return adHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}
