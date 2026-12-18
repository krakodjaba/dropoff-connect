package digital.dropoff.mobile

import android.Manifest
import android.app.Activity
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import android.content.pm.PackageManager
import androidx.activity.viewModels
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.ui.graphics.Color
import digital.dropoff.mobile.ui.DropOffApp
import digital.dropoff.mobile.ui.MainViewModel

class MainActivity : ComponentActivity() {
    private val viewModel: MainViewModel by viewModels()

    override fun onStop() {
        viewModel.lockGuard()
        super.onStop()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            val vpnPermissionLauncher = rememberLauncherForActivityResult(
                ActivityResultContracts.StartActivityForResult(),
            ) { result ->
                if (result.resultCode == Activity.RESULT_OK) viewModel.startVpn()
            }
            val notificationPermissionLauncher = rememberLauncherForActivityResult(
                ActivityResultContracts.RequestPermission(),
            ) {
                val prepare = VpnService.prepare(this@MainActivity)
                if (prepare == null) viewModel.startVpn() else vpnPermissionLauncher.launch(prepare)
            }
            val colors = darkColorScheme(
                primary = Color(0xFFB8F36A),
                onPrimary = Color(0xFF10150A),
                secondary = Color(0xFF65D5D0),
                background = Color(0xFF080A0B),
                surface = Color(0xFF111516),
                surfaceVariant = Color(0xFF1A2021),
                onSurface = Color(0xFFE7ECE8),
                onSurfaceVariant = Color(0xFF9BA7A2),
                error = Color(0xFFFF7777),
            )
            MaterialTheme(colorScheme = colors) {
                DropOffApp(
                    viewModel = viewModel,
                    onConnect = {
                        if (viewModel.state.value.vpn.isConnected) {
                            viewModel.stopVpn()
                        } else {
                            val needsNotificationPermission = Build.VERSION.SDK_INT >= 33 &&
                                ContextCompat.checkSelfPermission(this@MainActivity, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                            if (needsNotificationPermission) {
                                notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                            } else {
                                val prepare = VpnService.prepare(this@MainActivity)
                                if (prepare == null) viewModel.startVpn() else vpnPermissionLauncher.launch(prepare)
                            }
                        }
                    },
                )
            }
        }
    }
}
