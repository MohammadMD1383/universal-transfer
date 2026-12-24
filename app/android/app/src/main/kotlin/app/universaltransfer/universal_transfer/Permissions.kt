package app.universaltransfer.universal_transfer

import android.Manifest.permission as P
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings

/** What the app asks the person to allow, for the page that explains each one. */
class Permissions(private val a: MainActivity) {
    /** [any]: one of [names] is enough, such as an approximate location. */
    private class Group(val id: String, val names: List<String>, val any: Boolean = false)

    /** Which ones there are, and what each is good for, depends on the Android version. */
    private val groups = buildList {
        val sdk = Build.VERSION.SDK_INT
        val place = listOf(P.ACCESS_FINE_LOCATION, P.ACCESS_COARSE_LOCATION)
        if (sdk >= 31) {
            add(Group("nearby", buildList {
                addAll(listOf(P.BLUETOOTH_SCAN, P.BLUETOOTH_CONNECT, P.BLUETOOTH_ADVERTISE))
                if (sdk >= 33) add(P.NEARBY_WIFI_DEVICES)
            }))
        }
        if (sdk < 31) add(Group("locationNearby", place))
        if (sdk in 31..32) add(Group("locationWifi", place))
        if (sdk >= 33) add(Group("notifications", listOf(P.POST_NOTIFICATIONS)))
        if (sdk < 29) add(Group("storage", listOf(P.WRITE_EXTERNAL_STORAGE)))
        if (a.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) add(Group("camera", listOf(P.CAMERA)))
        if (a.packageManager.hasSystemFeature(PackageManager.FEATURE_MICROPHONE)) add(Group("microphone", listOf(P.RECORD_AUDIO)))
        add(Group("contacts", listOf(P.READ_CONTACTS)))
        if (sdk >= 33) add(Group("location", place, any = true))
    }

    private fun has(p: String) = a.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED

    private fun has(g: Group) = if (g.any) g.names.any(::has) else g.names.all(::has)

    /** Android does not say here whether it would still show the question. That is known only after asking. */
    fun list() = groups.map { mapOf("id" to it.id, "state" to if (has(it)) "allowed" else "ask") }

    fun ask(id: String, r: MainActivity.Reply) {
        val g = groups.first { it.id == id }
        if (has(g)) return r.ok("allowed")
        a.withPermissions(g.names) { _ ->
            r.ok(
                when {
                    has(g) -> "allowed"
                    g.names.any(a::shouldShowRequestPermissionRationale) -> "ask"
                    else -> "settings"
                }
            )
        }
    }

    fun openSettings() = a.startActivity(
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", a.packageName, null))
    )
}
