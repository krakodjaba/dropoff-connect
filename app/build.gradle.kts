import org.cyclonedx.Version
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.net.URI
import java.security.MessageDigest
import java.util.zip.ZipFile
import java.util.zip.ZipInputStream

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.cyclonedx.bom")
}

// The published APK SBOM must describe exactly the Release runtime graph.
// Keep test/build-only configurations out and fail if any runtime dependency cannot resolve.
tasks.cyclonedxDirectBom {
    includeConfigs = listOf("releaseRuntimeClasspath")
    schemaVersion = Version.VERSION_16
    includeLicenseText = true
    failOnUnresolvedDependencies = true
}

// Production signing is deliberately independent from Debug CI.
// Release packaging is blocked below unless all secrets and the keystore file exist.
val releaseStore = System.getenv("DROP_OFF_KEYSTORE")
val releaseStorePassword = System.getenv("DROP_OFF_KEYSTORE_PASSWORD")
val releaseKeyAlias = System.getenv("DROP_OFF_KEY_ALIAS")
val releaseKeyPassword = System.getenv("DROP_OFF_KEY_PASSWORD")
val releaseSigningReady = listOf(releaseStore, releaseStorePassword, releaseKeyAlias, releaseKeyPassword).all { !it.isNullOrBlank() }

val libXrayVersion = "v26.11.9"
val libXrayZipSha256 = "1b1aa12124a7112af983a6cea74c77f27aadc6b650acf3c5a57019619ba9fa48"
val libXrayAarSha256 = "4ddb0608ffee6e642ab9cda056c37df0b420a6b1e2be7292de33a1a3f3ca7a9a"
val libXrayAar = layout.projectDirectory.file("libs/libXray.aar")

// SHA-256 Git blob object IDs pin the exact runtime executables stored in this source tree.
// The Gradle task verifies both the checked-out files and the APK entries after packaging.
val nativeRuntimeBlobPins = mapOf(
    "libarti.so" to "c7dbb46f8c34bb1de99a0dfcae794fe82339aa4470a2bc79f65ef06b037c98c3",
    "liblyrebird.so" to "42ec767c4c818a54456402bcb312e70a0621802e3f773436af42a5c6047f4e6c",
)

fun fileSha256(file: File): String {
    val digest = MessageDigest.getInstance("SHA-256")
    file.inputStream().use { input ->
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
        }
    }
    return digest.digest().joinToString("") { byte -> (byte.toInt() and 0xff).toString(16).padStart(2, '0') }
}

fun gitBlobSha256(file: File): String {
    val digest = MessageDigest.getInstance("SHA-256")
    digest.update("blob ${file.length()}\u0000".toByteArray(Charsets.UTF_8))
    file.inputStream().use { input ->
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
        }
    }
    return digest.digest().joinToString("") { byte -> (byte.toInt() and 0xff).toString(16).padStart(2, '0') }
}

fun gitBlobSha256(entry: java.util.zip.ZipEntry, input: InputStream): String {
    val digest = MessageDigest.getInstance("SHA-256")
    digest.update("blob ${entry.size}\u0000".toByteArray(Charsets.UTF_8))
    input.use {
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val count = it.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
        }
    }
    return digest.digest().joinToString("") { byte -> (byte.toInt() and 0xff).toString(16).padStart(2, '0') }
}

fun verifyArm64Elf(file: File) {
    val header = ByteArray(20)
    file.inputStream().use { input ->
        check(input.read(header) == header.size) { "Truncated ELF header: ${file.name}" }
    }
    check(
        header[0] == 0x7f.toByte() && header[1] == 'E'.code.toByte() &&
            header[2] == 'L'.code.toByte() && header[3] == 'F'.code.toByte()
    ) { "${file.name} is not ELF" }
    check(header[4] == 2.toByte() && header[5] == 1.toByte()) {
        "${file.name} must be ELF64 little-endian"
    }
    val machine = (header[18].toInt() and 0xff) or ((header[19].toInt() and 0xff) shl 8)
    check(machine == 183) { "${file.name} ELF machine is $machine; expected AArch64 (183)" }
}

val nativeRuntimeFiles = nativeRuntimeBlobPins.keys.associateWith { name ->
    layout.projectDirectory.file("src/main/jniLibs/arm64-v8a/$name").asFile
}

val verifyNativeSourceRuntime = tasks.register("verifyNativeSourceRuntime") {
    group = "verification"
    description = "Verifies pinned Arti and Lyrebird source binaries using SHA-256 Git blob IDs and ELF headers."
    inputs.files(nativeRuntimeFiles.values)
    doLast {
        nativeRuntimeFiles.forEach { (name, file) ->
            check(file.isFile) { "Required native runtime binary is missing: ${file.absolutePath}" }
            verifyArm64Elf(file)
            val actual = gitBlobSha256(file)
            val expected = nativeRuntimeBlobPins.getValue(name)
            check(actual == expected) {
                "Native source integrity mismatch for $name: expected Git blob SHA-256 $expected, got $actual"
            }
            logger.lifecycle("Verified source $name · Git blob SHA-256 $actual · ${file.length()} bytes")
        }
    }
}

val fetchLibXray = tasks.register("fetchLibXray") {
    group = "setup"
    description = "Downloads and verifies the upstream libXray Android AAR."
    outputs.file(libXrayAar)
    outputs.upToDateWhen { false }
    doLast {
        val outputAar = libXrayAar.asFile
        outputAar.parentFile.mkdirs()
        fun sha256(file: File): String = MessageDigest.getInstance("SHA-256").digest(file.readBytes())
            .joinToString("") { byte -> (byte.toInt() and 0xff).toString(16).padStart(2, '0') }
        // The source archive includes this exact upstream AAR. Verify it and use
        // it offline; download the upstream ZIP only when the bundled AAR is absent
        // or fails the digest pin.
        if (outputAar.isFile && outputAar.length() > 1_000_000L && sha256(outputAar) == libXrayAarSha256) {
            logger.lifecycle("Verified bundled libXray AAR: ${outputAar.length()} bytes")
            return@doLast
        }
        val archive = layout.buildDirectory.file("downloads/libxray-android-$libXrayVersion.zip").get().asFile
        archive.parentFile.mkdirs()
        if (!archive.exists()) {
            val partial = archive.resolveSibling(archive.name + ".part")
            partial.delete()
            val url = URI("https://github.com/XTLS/libXray/releases/download/$libXrayVersion/libxray-android.zip").toURL()
            url.openConnection().apply {
                connectTimeout = 20_000
                readTimeout = 90_000
                getInputStream().use { input -> partial.outputStream().use { output -> input.copyTo(output) } }
            }
            check(partial.renameTo(archive)) { "Unable to finalize libXray download" }
        }
        val actualHash = MessageDigest.getInstance("SHA-256").digest(archive.readBytes())
            .joinToString("") { byte -> (byte.toInt() and 0xff).toString(16).padStart(2, '0') }
        check(actualHash == libXrayZipSha256) {
            "libXray archive SHA-256 mismatch: expected $libXrayZipSha256, got $actualHash"
        }
        // Always replace the local AAR from the verified ZIP; a modified local .aar is never trusted.
        ZipFile(archive).use { zip ->
            val entry = zip.entries().asSequence().firstOrNull {
                it.name.substringAfterLast('/') == "libXray.aar"
            } ?: error("libXray.aar not found inside upstream archive")
            zip.getInputStream(entry).use { input -> outputAar.outputStream().use { output -> input.copyTo(output) } }
        }
        check(outputAar.length() > 1_000_000L) { "Extracted AAR is unexpectedly small" }
        val aarHash = sha256(outputAar)
        check(aarHash == libXrayAarSha256) {
            "Extracted libXray AAR SHA-256 mismatch: expected $libXrayAarSha256, got $aarHash"
        }
        logger.lifecycle("Verified libXray AAR extracted: ${outputAar.length()} bytes")
    }
}

android {
    namespace = "digital.dropoff.mobile"
    // Compose 1.13.1 metadata requires Android API 37.1 (Android 17 QPR1).
    // This is compile-time only; targetSdk remains independently controlled below.
    compileSdk {
        version = release(37) {
            minorApiLevel = 1
        }
    }

    defaultConfig {
        applicationId = "digital.dropoff.mobile"
        minSdk = 28
        targetSdk = 36
        versionCode = 20
        versionName = "0.4.0-p4.3.0-runtime-recovery"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        ndk { abiFilters += listOf("arm64-v8a") }
    }

    buildFeatures { compose = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    packaging {
        // libarti.so is an Android-targeted PIE executable packaged in jniLibs and
        // launched from nativeLibraryDir. Legacy extraction gives it executable mode.
        jniLibs {
            useLegacyPackaging = true
            // Arti is a PIE executable stored under the .so convention only so
            // Android extracts it into nativeLibraryDir. Do not strip it as a shared library.
            keepDebugSymbols += setOf("**/libarti.so", "**/liblyrebird.so")
        }
        resources.excludes += setOf("META-INF/DEPENDENCIES", "META-INF/LICENSE*", "META-INF/NOTICE*")
    }
    signingConfigs {
        if (releaseSigningReady) {
            create("production") {
                storeFile = file(requireNotNull(releaseStore))
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }
    buildTypes {
        getByName("release") {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            if (releaseSigningReady) signingConfig = signingConfigs.getByName("production")
        }
    }
    testOptions { unitTests.isReturnDefaultValues = true }
}

val generatedOpenSourceLicenses = layout.buildDirectory.dir("generated/openSourceLicenses")
val generateOpenSourceLicenses = tasks.register<Copy>("generateOpenSourceLicenses") {
    from(rootProject.file("LICENSE")) {
        into("licenses")
        rename { "DROP-OFF-LICENSE-Apache-2.0.txt" }
    }
    from(rootProject.file("docs/THIRD_PARTY_NOTICES.md")) {
        into("licenses")
    }
    from(rootProject.file("licenses")) {
        include(
            "**/*.txt", "**/*.md",
            "**/LICENSE*", "**/license*", "**/NOTICE*", "**/notice*",
            "**/COPYING*", "**/copying*", "**/UNLICENSE*", "**/unlicense*",
            "**/COPYRIGHT*", "**/copyright*",
            "**/AL2.0", "**/al2.0", "**/LGPL2.1", "**/lgpl2.1",
            "**/DEPENDENCIES", "**/dependencies",
            "**/THIRD-PARTY-NOTICES*", "**/THIRD_PARTY_NOTICES*",
            "**/THIRD-PARTY-LICENSES*", "**/THIRD_PARTY_LICENSES*", "**/PATENTS"
        )
        into("licenses/third-party")
    }
    into(generatedOpenSourceLicenses)
}
android.sourceSets.getByName("main").assets.srcDir(generatedOpenSourceLicenses.get().asFile)
tasks.named("preBuild").configure {
    dependsOn(generateOpenSourceLicenses)
}

// Fail closed at the actual Release packaging boundary. Debug CI remains buildable
// without production credentials; an unsigned Release APK must never be produced.
tasks.configureEach {
    if (name == "packageRelease" || name == "validateSigningRelease") {
        doFirst {
            check(releaseSigningReady) {
                "Release signing is mandatory. Set DROP_OFF_KEYSTORE, DROP_OFF_KEYSTORE_PASSWORD, DROP_OFF_KEY_ALIAS and DROP_OFF_KEY_PASSWORD."
            }
            check(file(requireNotNull(releaseStore)).isFile) {
                "DROP_OFF_KEYSTORE does not point to an existing keystore file."
            }
        }
    }
}


dependencies {
    implementation(files("libs/libXray.aar"))

    val composeBom = platform("androidx.compose:compose-bom:2026.12.00")
    implementation(composeBom)
    androidTestImplementation(composeBom)
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("androidx.activity:activity-ktx:1.13.0")
    implementation("androidx.core:core-ktx:1.19.1")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.11.1")
    implementation("androidx.lifecycle:lifecycle-viewmodel-ktx:2.11.1")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.11.1")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-core")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("com.google.zxing:core:3.5.4")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20261213")
}

tasks.named("preBuild").configure { dependsOn(fetchLibXray, verifyNativeSourceRuntime) }

val verifyDebugApkNativeIntegrity = tasks.register("verifyDebugApkNativeIntegrity") {
    group = "verification"
    description = "Verifies the Arti and Lyrebird binaries inside app-debug.apk match the pinned source Git blob IDs."
    dependsOn("assembleDebug")
    doLast {
        val apkFile = layout.buildDirectory.file("outputs/apk/debug/app-debug.apk").get().asFile
        check(apkFile.isFile) { "Debug APK is missing: ${apkFile.absolutePath}" }
        ZipFile(apkFile).use { zip ->
            nativeRuntimeBlobPins.forEach { (name, expected) ->
                val entry = zip.getEntry("lib/arm64-v8a/$name")
                    ?: error("APK does not contain lib/arm64-v8a/$name")
                val actual = zip.getInputStream(entry).use { input -> gitBlobSha256(entry, input) }
                check(actual == expected) {
                    "APK native integrity mismatch for $name: expected $expected, got $actual"
                }
                logger.lifecycle("Verified APK $name · Git blob SHA-256 $actual · ${entry.size} bytes")
            }
        }
    }
}


val collectReleaseRuntimeLicenseTexts = tasks.register("collectReleaseRuntimeLicenseTexts") {
    group = "verification"
    description = "Extracts and hashes all embedded LICENSE/NOTICE resources from resolved Release runtime artifacts."
    doLast {
        val inventoryFile = rootProject.file("licenses/SBOM/gradle-runtime-license-inventory.json")
        inventoryFile.delete()
        val inventoryRoot = rootProject.file("licenses/SBOM/upstream-licenses/gradle-dependencies")
        inventoryRoot.deleteRecursively()
        inventoryRoot.mkdirs()
        val resolvedRuntimeArtifacts = configurations.getByName("releaseRuntimeClasspath")
            .resolvedConfiguration.resolvedArtifacts
        val runtimeArtifactGroups = resolvedRuntimeArtifacts.groupBy { artifact ->
            val id = artifact.moduleVersion.id
            listOf(id.group, artifact.name, id.version, artifact.classifier ?: "default", artifact.file.name).joinToString("|")
        }
        runtimeArtifactGroups.forEach { (identity, duplicates) ->
            val hashes = duplicates.map { fileSha256(it.file) }.distinct()
            check(hashes.size == 1) {
                "Release runtime graph contains conflicting files for artifact identity $identity."
            }
        }
        // Gradle may expose the same resolved artifact more than once through
        // variant edges. Inventory each unique coordinate/file identity once,
        // but fail closed if duplicate identities point to different bytes.
        val runtimeArtifacts = runtimeArtifactGroups.values.map { it.first() }
            .sortedBy { artifact ->
                val id = artifact.moduleVersion.id
                "${id.group}:${artifact.name}:${id.version}:${artifact.classifier ?: "default"}:${artifact.file.name}"
            }
        check(runtimeArtifacts.isNotEmpty()) { "Release runtime classpath resolved no artifacts." }

        val inventory = mutableListOf<Map<String, Any?>>()
        runtimeArtifacts.forEachIndexed { index, artifact ->
            val moduleId = artifact.moduleVersion.id
            val group = moduleId.group.ifBlank { "local" }
            val name = artifact.name
            val version = moduleId.version
            val classifier = artifact.classifier ?: "default"
            val artifactFile = artifact.file
            check(artifactFile.isFile) { "Resolved runtime artifact is not a file: ${artifactFile.name}" }

            fun safeSegment(value: String): String =
                value.replace(Regex("[^A-Za-z0-9._-]"), "_")

            val folderName = "%04d-%s-%s-%s-%s".format(
                index + 1,
                safeSegment(group),
                safeSegment(name),
                safeSegment(version),
                safeSegment(classifier)
            )
            val componentDir = File(inventoryRoot, folderName)
            val files = mutableListOf<Map<String, String>>()
            fun isLicenseText(path: String): Boolean {
                val leaf = path.substringAfterLast('/').uppercase()
                if (leaf.endsWith(".JAR") || leaf.endsWith(".ZIP") || leaf.endsWith(".AAR")) return false
                return leaf.startsWith("LICENSE") ||
                    leaf.startsWith("NOTICE") ||
                    leaf.startsWith("COPYING") ||
                    leaf.startsWith("UNLICENSE") ||
                    leaf.startsWith("COPYRIGHT") ||
                    leaf.startsWith("THIRD-PARTY-NOTICES") ||
                    leaf.startsWith("THIRD_PARTY_NOTICES") ||
                    leaf.startsWith("THIRD-PARTY-LICENSES") ||
                    leaf.startsWith("THIRD_PARTY_LICENSES") ||
                    leaf == "PATENTS" ||
                    leaf == "AL2.0" ||
                    leaf == "LGPL2.1" ||
                    leaf == "DEPENDENCIES"
            }
            fun readBounded(input: InputStream, maxBytes: Long, label: String): ByteArray {
                val output = ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                var total = 0L
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    total += count.toLong()
                    check(total <= maxBytes) { "Archive entry exceeds the extraction limit: ${label}" }
                    output.write(buffer, 0, count)
                }
                return output.toByteArray()
            }
            fun copyLicenseText(relativePath: String, bytes: ByteArray) {
                val normalizedPath = relativePath.replace('\\', '/')
                check(!normalizedPath.startsWith("/") && normalizedPath.split('/').none { it == ".." }) {
                    "Unsafe license path in ${artifactFile.name}: ${normalizedPath}"
                }
                check(files.none { it["path"] == normalizedPath }) {
                    "Duplicate license path in ${artifactFile.name}: ${normalizedPath}"
                }
                val destination = File(componentDir, normalizedPath)
                check(destination.canonicalPath.startsWith(componentDir.canonicalPath + File.separator)) {
                    "License path escapes inventory directory: ${normalizedPath}"
                }
                destination.parentFile.mkdirs()
                destination.writeBytes(bytes)
                files += mapOf(
                    "path" to normalizedPath,
                    "sha256" to fileSha256(destination)
                )
            }
            fun scanNestedArchive(input: InputStream, prefix: String, depth: Int) {
                ZipInputStream(input).use { nestedZip ->
                    while (true) {
                        val nestedEntry = nestedZip.nextEntry ?: break
                        if (nestedEntry.isDirectory) {
                            nestedZip.closeEntry()
                            continue
                        }
                        val nestedName = nestedEntry.name.replace('\\', '/')
                        check(!nestedName.startsWith("/") && nestedName.split('/').none { it == ".." }) {
                            "Unsafe nested archive path in ${artifactFile.name}: ${nestedName}"
                        }
                        val nestedPath = "$prefix/$nestedName"
                        when {
                            isLicenseText(nestedName) -> copyLicenseText(nestedPath, readBounded(nestedZip, 16L * 1024L * 1024L, nestedPath))
                            depth < 2 && (nestedName.endsWith(".jar", ignoreCase = true) || nestedName.endsWith(".zip", ignoreCase = true) || nestedName.endsWith(".aar", ignoreCase = true)) ->
                                scanNestedArchive(ByteArrayInputStream(readBounded(nestedZip, 128L * 1024L * 1024L, nestedPath)), nestedPath, depth + 1)
                        }
                        nestedZip.closeEntry()
                    }
                }
            }
            if (artifactFile.extension.lowercase() in setOf("jar", "aar", "zip")) {
                ZipFile(artifactFile).use { zip ->
                    val entries = zip.entries()
                    while (entries.hasMoreElements()) {
                        val entry = entries.nextElement()
                        if (entry.isDirectory) continue
                        val relativePath = entry.name.replace('\\', '/')
                        check(!relativePath.startsWith("/") && relativePath.split('/').none { it == ".." }) {
                            "Unsafe archive path in ${artifactFile.name}: ${relativePath}"
                        }
                        when {
                            isLicenseText(relativePath) ->
                                zip.getInputStream(entry).use { input -> copyLicenseText(relativePath, readBounded(input, 16L * 1024L * 1024L, relativePath)) }
                            relativePath.endsWith(".jar", ignoreCase = true) || relativePath.endsWith(".zip", ignoreCase = true) || relativePath.endsWith(".aar", ignoreCase = true) -> {
                                check(entry.size <= 128L * 1024L * 1024L) {
                                    "Nested archive exceeds the extraction limit in ${artifactFile.name}: ${relativePath}"
                                }
                                zip.getInputStream(entry).use { input -> scanNestedArchive(input, relativePath, 1) }
                            }
                        }
                    }
                }
            }

            files.sortBy { it["path"] }
            val purl = if (group != "local" && version != "unspecified") {
                "pkg:maven/${group}/${name}@${version}"
            } else {
                ""
            }
            inventory += linkedMapOf(
                "group" to group,
                "name" to name,
                "version" to version,
                "classifier" to classifier,
                "purl" to purl,
                "artifactFileName" to artifactFile.name,
                "artifactSha256" to fileSha256(artifactFile),
                "bundlePath" to "upstream-licenses/gradle-dependencies/${folderName}",
                "licenseFileCount" to files.size,
                "status" to if (files.isEmpty()) "no-embedded-license-file-found" else "license-files-captured",
                "files" to files
            )
        }

        inventoryFile.parentFile.mkdirs()
        inventoryFile.writeText(
            groovy.json.JsonOutput.prettyPrint(groovy.json.JsonOutput.toJson(inventory)),
            Charsets.UTF_8
        )
        val noEmbeddedLicenseCount = inventory.count { (it["licenseFileCount"] as? Number)?.toInt() == 0 }
        logger.lifecycle(
            "Gradle runtime artifacts: ${inventory.size}; embedded license/notice files: ${inventory.sumOf { (it["licenseFileCount"] as Number).toInt() }}; artifacts without embedded license files: ${noEmbeddedLicenseCount}"
        )
    }
}

fun verifyLicenseInventoryInApk(zip: ZipFile, inventoryFile: File, inventoryName: String) {
    check(inventoryFile.isFile) {
        "Required ${inventoryName} license inventory is missing: ${inventoryFile.absolutePath}"
    }
    val inventoryJson = inventoryFile.readText(Charsets.UTF_8).removePrefix("\uFEFF")
    val entries = groovy.json.JsonSlurper().parseText(inventoryJson) as? List<*>
        ?: error("${inventoryName} license inventory is not a JSON array.")
    check(entries.isNotEmpty()) { "${inventoryName} license inventory is empty." }
    entries.forEach { rawEntry ->
        val entry = rawEntry as? Map<*, *> ?: error("${inventoryName} inventory contains an invalid entry.")
        val bundlePath = entry["bundlePath"] as? String
            ?: error("${inventoryName} inventory entry has no bundlePath.")
        val files = entry["files"] as? List<*>
            ?: error("${inventoryName} inventory entry has no files list.")
        val expectedFileCount = (entry["licenseFileCount"] as? Number)?.toInt()
            ?: error("${inventoryName} inventory entry has no licenseFileCount.")
        check(files.size == expectedFileCount) {
            "${inventoryName} inventory entry has an incomplete license-file list: ${bundlePath}"
        }
        if (files.isEmpty()) return@forEach
        files.forEach { rawFile ->
            val fileRecord = rawFile as? Map<*, *> ?: error("${inventoryName} inventory contains an invalid file record.")
            val relativePath = fileRecord["path"] as? String
                ?: error("${inventoryName} license file record has no path.")
            val expectedHash = fileRecord["sha256"] as? String
                ?: error("${inventoryName} license file record has no SHA-256.")
            check(!bundlePath.startsWith("/") && !bundlePath.contains("..") &&
                !relativePath.startsWith("/") && !relativePath.contains("..")) {
                "${inventoryName} inventory contains an unsafe path."
            }
            val assetPath = ("assets/licenses/third-party/SBOM/" +
                bundlePath.trimStart('/', '\\').replace('\\', '/') + "/" +
                relativePath.trimStart('/', '\\').replace('\\', '/')).replace("//", "/")
            val apkEntry = zip.getEntry(assetPath)
                ?: error("Release APK is missing upstream license asset: ${assetPath}")
            val actualHash = zip.getInputStream(apkEntry).use { input ->
                val digest = MessageDigest.getInstance("SHA-256")
                digest.update(input.readBytes())
                digest.digest().joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }
            }
            check(actualHash.equals(expectedHash, ignoreCase = true)) {
                "Release APK license asset hash mismatch for ${assetPath}: expected ${expectedHash}, got ${actualHash}"
            }
        }
    }
}

val verifyReleaseRuntimeArtifactInventory = tasks.register("verifyReleaseRuntimeArtifactInventory") {
    group = "verification"
    description = "Verifies the resolved Release runtime artifacts against the generated SBOM license inventory."
    mustRunAfter(collectReleaseRuntimeLicenseTexts)
    doLast {
        val gradleLicenseInventoryFile = rootProject.file("licenses/SBOM/gradle-runtime-license-inventory.json")
        check(gradleLicenseInventoryFile.isFile) {
            "Gradle runtime license inventory is missing: ${gradleLicenseInventoryFile.absolutePath}"
        }
        val rawInventory = groovy.json.JsonSlurper().parse(gradleLicenseInventoryFile) as? List<*>
            ?: error("Gradle runtime license inventory is not a JSON array.")
        val expectedArtifacts = rawInventory.associate { rawEntry ->
            val entry = rawEntry as? Map<*, *> ?: error("Invalid Gradle runtime inventory entry.")
            val key = listOf("group", "name", "version", "classifier", "artifactFileName")
                .joinToString("|") { field -> entry[field]?.toString() ?: "" }
            val hash = entry["artifactSha256"]?.toString()
                ?: error("Gradle runtime inventory entry has no artifact SHA-256: $key")
            key to hash
        }
        check(expectedArtifacts.size == rawInventory.size) {
            "Gradle runtime license inventory contains duplicate artifact identities."
        }
        val actualArtifacts = configurations.getByName("releaseRuntimeClasspath")
            .resolvedConfiguration.resolvedArtifacts
        val actualArtifactGroups = actualArtifacts.groupBy { artifact ->
            val moduleId = artifact.moduleVersion.id
            val group = moduleId.group.ifBlank { "local" }
            val classifier = artifact.classifier ?: "default"
            listOf(group, artifact.name, moduleId.version, classifier, artifact.file.name).joinToString("|")
        }
        actualArtifactGroups.forEach { (identity, duplicates) ->
            val hashes = duplicates.map { fileSha256(it.file) }.distinct()
            check(hashes.size == 1) {
                "Release runtime graph contains conflicting files for artifact identity $identity."
            }
        }
        val actualArtifactHashes = actualArtifactGroups.mapValues { (_, duplicates) ->
            fileSha256(duplicates.first().file)
        }
        check(actualArtifactHashes.keys == expectedArtifacts.keys) {
            "Release runtime dependency graph changed after SBOM/license inventory generation."
        }
        expectedArtifacts.forEach { (key, expectedHash) ->
            val actualHash = actualArtifactHashes[key]
            check(actualHash == expectedHash) {
                "Release runtime artifact hash differs from approved inventory for $key: expected $expectedHash, got $actualHash"
            }
        }
        logger.lifecycle("Verified ${actualArtifactHashes.size} Release runtime artifacts against license inventory SHA-256 pins.")
    }
}
val verifyReleaseApkNativeIntegrity = tasks.register("verifyReleaseApkNativeIntegrity") {
    group = "verification"
    description = "Verifies Arti and Lyrebird binaries in app-release.apk against pinned source Git blob IDs."
    dependsOn("assembleRelease")
    dependsOn(verifyReleaseRuntimeArtifactInventory)
    doLast {
        val apkFile = layout.buildDirectory.file("outputs/apk/release/app-release.apk").get().asFile
        check(apkFile.isFile) { "Release APK is missing: ${apkFile.absolutePath}" }
        ZipFile(apkFile).use { zip ->
            nativeRuntimeBlobPins.forEach { (name, expected) ->
                val entry = zip.getEntry("lib/arm64-v8a/$name")
                    ?: error("Release APK does not contain lib/arm64-v8a/$name")
                val actual = zip.getInputStream(entry).use { input -> gitBlobSha256(entry, input) }
                check(actual == expected) {
                    "Release APK native integrity mismatch for $name: expected $expected, got $actual"
                }
                logger.lifecycle("Verified release APK $name · Git blob SHA-256 $actual · ${entry.size} bytes")
            }
            val requiredLicenseAssets = listOf(
                "assets/licenses/DROP-OFF-LICENSE-Apache-2.0.txt",
                "assets/licenses/THIRD_PARTY_NOTICES.md",
                "assets/licenses/third-party/libXray-MIT.txt",
                "assets/licenses/third-party/Xray-core-MPL-2.0.txt",
                "assets/licenses/third-party/arti-2.9.0/LICENSE-APACHE",
                "assets/licenses/third-party/lyrebird-0.10.1/LICENSE"
            )
            requiredLicenseAssets.forEach { path ->
                check(zip.getEntry(path) != null) {
                    "Release APK is missing required open-source license asset: $path"
                }
                logger.lifecycle("Verified release APK license asset: $path")
            }
            verifyLicenseInventoryInApk(
                zip,
                rootProject.file("licenses/SBOM/arti-crate-license-inventory.json"),
                "Arti"
            )
            verifyLicenseInventoryInApk(
                zip,
                rootProject.file("licenses/SBOM/lyrebird-module-license-inventory.json"),
                "Lyrebird"
            )
            verifyLicenseInventoryInApk(
                zip,
                rootProject.file("licenses/SBOM/gradle-runtime-license-inventory.json"),
                "Gradle runtime"
            )
        }
    }
}

// Release signing is injected via environment variables; never commit keystores or passwords.
