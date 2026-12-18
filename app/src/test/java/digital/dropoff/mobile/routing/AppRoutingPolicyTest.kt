package digital.dropoff.mobile.routing

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class AppRoutingPolicyTest {
    @Test fun onlySelectedRequiresAtLeastOnePackage() {
        assertThrows(IllegalArgumentException::class.java) {
            AppRoutingPolicy.validate(AppRoutingMode.ONLY_SELECTED, emptySet())
        }
    }

    @Test fun validatesAndNormalizesPackageNames() {
        AppRoutingPolicy.validate(AppRoutingMode.EXCLUDE_SELECTED, setOf("org.example.app", "com.example.client"))
        assertEquals(listOf("com.example.client", "org.example.app"), AppRoutingPolicy.normalize(listOf("org.example.app", "com.example.client", "org.example.app")))
    }

    @Test fun rejectsMalformedPackageName() {
        assertThrows(IllegalArgumentException::class.java) {
            AppRoutingPolicy.validate(AppRoutingMode.EXCLUDE_SELECTED, setOf("../not.a.package"))
        }
    }

    @Test fun rejectsMoreThanMaximumPackages() {
        val packages = (1..(AppRoutingPolicy.MAX_PACKAGES + 1)).map { "org.example.app$it" }
        assertThrows(IllegalArgumentException::class.java) {
            AppRoutingPolicy.validate(AppRoutingMode.EXCLUDE_SELECTED, packages)
        }
    }
}
