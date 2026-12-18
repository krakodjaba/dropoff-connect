package digital.dropoff.mobile.privacy

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class PrivacySettingsTest {
    @Test fun providerPresetsAreHttpsAndUseNumericBootstrap() {
        assertEquals("https://1.1.1.1/dns-query", DnsSettings(DnsProvider.CLOUDFLARE).dohUrl)
        assertEquals("https://dns.google/dns-query", DnsSettings(DnsProvider.GOOGLE).dohUrl)
        assertEquals("https://dns.quad9.net/dns-query", DnsSettings(DnsProvider.QUAD9).dohUrl)
        assertEquals("8.8.8.8:53", DnsSettings(DnsProvider.GOOGLE).bootstrapResolver)
        assertEquals("9.9.9.9:53", DnsSettings(DnsProvider.QUAD9).bootstrapResolver)
    }

    @Test fun customDohAcceptsIpv4Literal() {
        DnsSettings(DnsProvider.CUSTOM, "https://203.0.113.53:443/dns-query").validate()
    }

    @Test fun customDohAcceptsBracketedIpv6Literal() {
        DnsSettings(DnsProvider.CUSTOM, "https://[2606:4700:4700::1111]/dns-query").validate()
    }

    @Test fun customDohRejectsHostnameAndCleartext() {
        assertThrows(IllegalArgumentException::class.java) {
            DnsSettings(DnsProvider.CUSTOM, "https://dns.example.net/dns-query").validate()
        }
        assertThrows(IllegalArgumentException::class.java) {
            DnsSettings(DnsProvider.CUSTOM, "http://1.1.1.1/dns-query").validate()
        }
        assertThrows(IllegalArgumentException::class.java) {
            DnsSettings(DnsProvider.CUSTOM, "https://[fe80::1%25wlan0]/dns-query").validate()
        }
    }

    @Test fun trackerDomainsNormalizeCommentsAndDuplicates() {
        assertEquals(
            listOf("doubleclick.net", "example.org"),
            TrackerDomainPolicy.normalize(" DoubleClick.NET. # ads\nexample.org\ndoubleclick.net"),
        )
    }

    @Test fun trackerDomainsRejectWildcardAndMalformedEntries() {
        assertThrows(IllegalArgumentException::class.java) { TrackerDomainPolicy.normalize("*.example.org") }
        assertThrows(IllegalArgumentException::class.java) { TrackerDomainPolicy.normalize("not a domain") }
    }

    @Test fun trackerDomainLimitIsEnforced() {
        val domains = (1..(TrackerDomainPolicy.MAX_DOMAINS + 1)).joinToString("\n") { "tracker$it.example" }
        assertThrows(IllegalArgumentException::class.java) { TrackerDomainPolicy.normalize(domains) }
    }
}
