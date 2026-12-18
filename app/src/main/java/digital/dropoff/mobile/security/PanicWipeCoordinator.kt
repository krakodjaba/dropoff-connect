package digital.dropoff.mobile.security

import android.content.Context
import digital.dropoff.mobile.data.SecureStore
import java.io.File

object PanicWipeCoordinator {
    /**
     * Removes app-owned local state after Xray and the optional Arti subprocess have stopped.
     * This is logical sandbox deletion, not a forensic overwrite of flash storage.
     */
    fun wipeLocalState(context: Context, secureStore: SecureStore) {
        secureStore.wipeAndDeleteKey()

        // Delete application databases through Android's API before removing their directory.
        context.databaseList().forEach { name ->
            check(context.deleteDatabase(name)) { "Unable to remove app database: $name" }
        }

        val directories = listOfNotNull(
            context.filesDir,
            context.cacheDir,
            context.noBackupFilesDir,
            context.codeCacheDir,
            context.externalCacheDir,
            context.getExternalFilesDir(null),
        ).distinct()
        directories.forEach { directory ->
            if (directory.exists()) {
                check(directory.deleteRecursively()) { "Unable to remove ${directory.name}" }
            }
        }

        // The encrypted preference values have been committed as empty and the Keystore
        // alias deleted. Remove the now-empty XML file as a second cleanup step.
        val prefsFile = File(context.applicationInfo.dataDir, "shared_prefs/dropoff_secure_v1.xml")
        if (prefsFile.exists()) check(prefsFile.delete()) { "Unable to remove encrypted preferences file" }
        check(!File(context.noBackupFilesDir, "arti").exists()) { "Arti state remains after wipe" }
        check(!prefsFile.exists()) { "Encrypted preferences file remains after wipe" }
    }
}
