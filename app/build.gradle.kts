import java.io.File
import java.io.InputStream
import java.net.URI
import java.security.MessageDigest
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.ZipFile

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// Production signing is deliberately independent from Debug CI.
// Release packaging is blocked below unless all secrets and the keystore file exist.
val releaseStore = System.getenv("DROP_OFF_KEYSTORE")
val releaseStorePassword = System.getenv("DROP_OFF_KEYSTORE_PASSWORD")
val releaseKeyAlias = System.getenv("DROP_OFF_KEY_ALIAS")
val releaseKeyPassword = System.getenv("DROP_OFF_KEY_PASSWORD")
val releaseSigningReady = listOf(releaseStore, releaseStorePassword, releaseKeyAlias, releaseKeyPassword).all { !it.isNullOrBlank() }

val multiAbiEnabled = providers.gradleProperty("dropoff.multiAbi").orNull == "true"
val supportedAndroidAbis = listOf("arm64-v8a", "armeabi-v7a", "x86", "x86_64")
val nativeRuntimeAbis = if (multiAbiEnabled) supportedAndroidAbis else listOf("arm64-v8a")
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

val nativeRuntimeFiles = nativeRuntimeAbis.associateWith { abi ->
    mapOf(
        "libarti.so" to layout.projectDirectory.file("src/main/jniLibs/$abi/libarti.so").asFile,
        "liblyrebird.so" to layout.projectDirectory.file("src/main/jniLibs/$abi/liblyrebird.so").asFile,
    )
}

val verifyNativeSourceRuntime = tasks.register("verifyNativeSourceRuntime") {
    group = "verification"
    description = "Verifies native runtime files and their per-ABI checksum manifests."
    inputs.files(nativeRuntimeFiles.values.flatMap { it.values })
    doLast {
        nativeRuntimeFiles.forEach { (abi, files) ->
            val manifest = layout.projectDirectory.file(".build/native/" + abi + "/SHA256SUMS.txt").asFile
            val expectedHashes = if (multiAbiEnabled) {
                check(manifest.isFile) { "Missing native checksum manifest: " + manifest.absolutePath }
                manifest.readLines().associate { line ->
                    val parts = line.trim().split(Regex("\\s+"))
                    check(parts.size >= 2 && parts[0].matches(Regex("[0-9a-fA-F]{64}"))) { "Invalid SHA256SUMS line: " + line }
                    parts.last() to parts.first().lowercase()
                }
            } else emptyMap()
            files.forEach { (name, file) ->
                check(file.isFile) { "Required native runtime binary is missing: " + file.absolutePath }
                if (multiAbiEnabled) {
                    val expected = expectedHashes[name] ?: error("Missing checksum for " + abi + "/" + name)
                    val actual = fileSha256(file)
                    check(actual == expected) { "Native artifact checksum mismatch for " + abi + "/" + name }
                    logger.lifecycle("Verified " + abi + "/" + name + " SHA-256 " + actual)
                } else {
                    verifyArm64Elf(file)
                    val expected = nativeRuntimeBlobPins.getValue(name)
                    val actual = gitBlobSha256(file)
                    check(actual == expected) { "Native source integrity mismatch for " + name }
                    logger.lifecycle("Verified source " + name + " Git blob SHA-256 " + actual)
                }
            }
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



fun verifyAarElf(zip: ZipFile, entry: java.util.zip.ZipEntry, expectedClass: Int, expectedMachine: Int) : String {
    val header = zip.getInputStream(entry).use { it.readNBytes(64) }
    check(header.size >= 52) { "Truncated ELF header in ${entry.name}" }
    check(
        header[0] == 0x7f.toByte() && header[1] == 'E'.code.toByte() &&
            header[2] == 'L'.code.toByte() && header[3] == 'F'.code.toByte()
    ) { "${entry.name} is not ELF" }
    check(header[4].toInt() == expectedClass) {
        "${entry.name} ELF class mismatch: expected $expectedClass, got ${header[4].toInt()}"
    }
    check(header[5].toInt() == 1) { "${entry.name} must be little-endian ELF" }
    val elf64 = expectedClass == 2
    val headerBuffer = ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN)
    val elfType = headerBuffer.getShort(16).toInt() and 0xffff
    val machine = headerBuffer.getShort(18).toInt() and 0xffff
    check(elfType == 3) { "${entry.name} must be ET_DYN, got ELF type $elfType" }
    check(machine == expectedMachine) {
        "${entry.name} machine mismatch: expected $expectedMachine, got $machine"
    }
    val programHeaderOffset = if (elf64) headerBuffer.getLong(32) else headerBuffer.getInt(28).toLong() and 0xffffffffL
    val programHeaderSize = headerBuffer.getShort(if (elf64) 54 else 42).toInt() and 0xffff
    val programHeaderCount = headerBuffer.getShort(if (elf64) 56 else 44).toInt() and 0xffff
    val alignOffset = if (elf64) 48 else 28
    val vaddrOffset = if (elf64) 16 else 8
    val fileOffsetOffset = if (elf64) 8 else 4
    check(programHeaderOffset >= 0L && programHeaderSize >= (if (elf64) 56 else 32) && programHeaderCount > 0) {
        "${entry.name} has an invalid ELF program-header table"
    }
    val loadAlignments = mutableListOf<Long>()
    zip.getInputStream(entry).use { input ->
        input.skipNBytes(programHeaderOffset)
        repeat(programHeaderCount) {
            val ph = input.readNBytes(programHeaderSize)
            check(ph.size == programHeaderSize) { "Truncated ELF program header in ${entry.name}" }
            val buffer = ByteBuffer.wrap(ph).order(ByteOrder.LITTLE_ENDIAN)
            val type = buffer.getInt(0)
            if (type == 1) {
                val alignment = if (elf64) buffer.getLong(alignOffset) else buffer.getInt(alignOffset).toLong() and 0xffffffffL
                val virtualAddress = if (elf64) buffer.getLong(vaddrOffset) else buffer.getInt(vaddrOffset).toLong() and 0xffffffffL
                val fileOffset = if (elf64) buffer.getLong(fileOffsetOffset) else buffer.getInt(fileOffsetOffset).toLong() and 0xffffffffL
                check(alignment >= 16384L && (alignment and (alignment - 1L)) == 0L) {
                    "${entry.name} PT_LOAD alignment ${alignment.toString(16)} is below 16 KiB or not a power of two"
                }
                check(virtualAddress % alignment == fileOffset % alignment) {
                    "${entry.name} PT_LOAD virtual/file offsets are not congruent for alignment ${alignment.toString(16)}"
                }
                loadAlignments.add(alignment)
            }
        }
    }
    check(loadAlignments.isNotEmpty()) { "${entry.name} has no PT_LOAD segments" }
    return "${if (elf64) "ELF64" else "ELF32"} machine=$machine PT_LOAD alignments=${loadAlignments.joinToString(",") { "0x" + it.toString(16) }}"
}

val inspectLibXrayAbis = tasks.register("inspectLibXrayAbis") {
    group = "verification"
    description = "Inspects the verified libXray AAR and reports its packaged Android ABI coverage."
    dependsOn(fetchLibXray)
    inputs.file(libXrayAar)
    val reportFile = layout.buildDirectory.file("reports/native/libxray-abi-coverage.txt")
    outputs.file(reportFile)
    doLast {
        val aar = libXrayAar.asFile
        check(aar.isFile) { "Verified libXray AAR is missing: ${aar.absolutePath}" }
        val jniEntries = mutableMapOf<String, MutableList<String>>()
        val abiElfExpectations = mapOf(
            "arm64-v8a" to (2 to 183),
            "armeabi-v7a" to (1 to 40),
            "x86" to (1 to 3),
            "x86_64" to (2 to 62)
        )
        val elfReports = mutableListOf<String>()
        ZipFile(aar).use { zip ->
            zip.entries().asSequence().filter { !it.isDirectory }.forEach { entry ->
                val match = Regex("^jni/([^/]+)/(.+\\.so)$").matchEntire(entry.name)
                if (match != null) {
                    val abi = match.groupValues[1]
                    jniEntries.getOrPut(abi) { mutableListOf() }.add(match.groupValues[2])
                    val expected = abiElfExpectations[abi]
                        ?: error("Unexpected JNI ABI directory in libXray.aar: $abi")
                    elfReports.add("$abi/${match.groupValues[2]}: " +
                        verifyAarElf(zip, entry, expected.first, expected.second))
                }
            }
        }
        val supportedAbis = listOf("arm64-v8a", "armeabi-v7a", "x86", "x86_64")
        check(jniEntries.isNotEmpty()) {
            "No jni/<abi>/*.so entries were found in libXray.aar; inspect the upstream AAR layout before enabling ABI splits."
        }
        check("arm64-v8a" in jniEntries) {
            "The verified libXray AAR does not contain arm64-v8a JNI libraries; current production ABI would be broken."
        }
        val report = buildString {
            appendLine("AAR SHA-256: ${MessageDigest.getInstance("SHA-256").digest(aar.readBytes()).joinToString("") { "%02x".format(it) }}")
            appendLine("AAR size: ${aar.length()}")
            appendLine("Supported Android ABIs: ${supportedAbis.joinToString(", ")}")
            appendLine("ELF and 16 KiB page-alignment checks: PASS")
            appendLine()
            elfReports.sorted().forEach { appendLine(it) }
            appendLine()
            supportedAbis.forEach { abi ->
                val libs = jniEntries[abi]?.sorted().orEmpty()
                appendLine("$abi: ${if (libs.isEmpty()) "MISSING" else "PRESENT"}")
                libs.forEach { appendLine("  - $it") }
            }
            val unexpected = jniEntries.keys - supportedAbis.toSet()
            if (unexpected.isNotEmpty()) {
                appendLine()
                appendLine("Other ABI directories: ${unexpected.sorted().joinToString(", ")}")
            }
        }
        val output = reportFile.get().asFile
        output.parentFile.mkdirs()
        output.writeText(report)
        logger.lifecycle(report)
        logger.lifecycle("libXray ABI report: ${output.absolutePath}")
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
        versionCode = 22
        versionName = "0.4.0-p4.3.2-runtime-recovery"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        ndk { abiFilters += nativeRuntimeAbis }
    }

    splits {
        abi {
            isEnable = multiAbiEnabled
            reset()
            include(*supportedAndroidAbis.toTypedArray())
            isUniversalApk = true
        }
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
    val isReleasePackagingTask = name.startsWith("package") && name.endsWith("Release")
    val isReleaseSigningTask = name.startsWith("validateSigning") && name.endsWith("Release")
    if (isReleasePackagingTask || isReleaseSigningTask) {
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
    implementation("androidx.core:core-ktx:1.20.0")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.11.1")
    implementation("androidx.lifecycle:lifecycle-viewmodel-ktx:2.11.1")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.11.1")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-core")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")
    implementation("com.google.zxing:core:3.5.4")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20261213")
}

tasks.named("preBuild").configure { dependsOn(fetchLibXray, verifyNativeSourceRuntime, inspectLibXrayAbis) }

fun zipEntrySha256(zip: ZipFile, entry: java.util.zip.ZipEntry): String {
    val digest = MessageDigest.getInstance("SHA-256")
    zip.getInputStream(entry).use { input ->
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
        }
    }
    return digest.digest().joinToString("") { byte -> (byte.toInt() and 0xff).toString(16).padStart(2, '0') }
}

fun verifyApkSet(directory: File, buildType: String) {
    val apks = directory.listFiles { file -> file.isFile && file.extension == "apk" }?.sortedBy { it.name }.orEmpty()
    val expectedCount = if (multiAbiEnabled) 5 else 1
    check(apks.size == expectedCount) { "Expected " + expectedCount + " " + buildType + " APK(s), found " + apks.size + ": " + apks.map { it.name } }
    var universalCount = 0
    val splitAbis = mutableSetOf<String>()
    apks.forEach { apk ->
        ZipFile(apk).use { zip ->
            val presentAbis = zip.entries().asSequence().mapNotNull { entry ->
                Regex("^lib/([^/]+)/(libarti\\.so|liblyrebird\\.so)$").matchEntire(entry.name)?.groupValues?.get(1)
            }.toSet()
            val expectedSet = if (!multiAbiEnabled) setOf("arm64-v8a") else if (presentAbis == supportedAndroidAbis.toSet()) {
                universalCount++
                supportedAndroidAbis.toSet()
            } else {
                check(presentAbis.size == 1 && presentAbis.all { it in supportedAndroidAbis }) { "Invalid ABI set in " + apk.name + ": " + presentAbis }
                val abi = presentAbis.single()
                check(splitAbis.add(abi)) { "Duplicate ABI split APK for " + abi }
                setOf(abi)
            }
            check(presentAbis == expectedSet) { "APK ABI set mismatch in " + apk.name }
            expectedSet.forEach { abi ->
                listOf("libarti.so", "liblyrebird.so").forEach { name ->
                    val entry = zip.getEntry("lib/" + abi + "/" + name) ?: error("APK missing lib/" + abi + "/" + name)
                    val source = nativeRuntimeFiles.getValue(abi).getValue(name)
                    val expected = fileSha256(source)
                    val actual = zipEntrySha256(zip, entry)
                    check(actual == expected) { "APK native checksum mismatch: " + apk.name + " " + abi + "/" + name }
                }
            }
            if (buildType == "release") {
                listOf(
                    "assets/licenses/DROP-OFF-LICENSE-Apache-2.0.txt",
                    "assets/licenses/THIRD_PARTY_NOTICES.md",
                    "assets/licenses/third-party/libXray-MIT.txt",
                    "assets/licenses/third-party/Xray-core-MPL-2.0.txt"
                ).forEach { path -> check(zip.getEntry(path) != null) { "Release APK missing license asset: " + path } }
            }
        }
        logger.lifecycle("Verified " + buildType + " APK: " + apk.name)
    }
    if (multiAbiEnabled) {
        check(universalCount == 1) { "Expected exactly one Universal APK, found " + universalCount }
        check(splitAbis == supportedAndroidAbis.toSet()) { "ABI split set incomplete: " + splitAbis }
    }
}

val verifyDebugApkNativeIntegrity = tasks.register("verifyDebugApkNativeIntegrity") {
    group = "verification"
    description = "Verifies all ABI-specific and Universal Debug APK native runtime entries."
    dependsOn("assembleDebug")
    doLast { verifyApkSet(layout.buildDirectory.dir("outputs/apk/debug").get().asFile, "debug") }
}

val verifyReleaseApkNativeIntegrity = tasks.register("verifyReleaseApkNativeIntegrity") {
    group = "verification"
    description = "Verifies all ABI-specific and Universal Release APK native runtime entries and license assets."
    dependsOn("assembleRelease")
    doLast { verifyApkSet(layout.buildDirectory.dir("outputs/apk/release").get().asFile, "release") }
}

// Release signing is injected via environment variables; never commit keystores or passwords.
