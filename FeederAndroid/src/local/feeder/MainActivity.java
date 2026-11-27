package local.feeder;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.provider.Settings;
import android.webkit.JavascriptInterface;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Toast;

import java.util.Iterator;
import java.util.TreeMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import org.json.JSONObject;

public class MainActivity extends Activity {
    private WebView web;
    private Tuya tuya;
    private String configError;
    private final ExecutorService pool = Executors.newFixedThreadPool(3);

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        if (getActionBar() != null) getActionBar().hide();
        loadConfig();
        if (tuya != null) {
            // Background sync is best-effort; it must never stop the app from opening.
            try { History.schedule(this); } catch (RuntimeException e) { android.util.Log.w("feeder", "schedule", e); }
        }

        // System bars match the page (oat / cocoa in dark mode) instead of the theme's blue.
        boolean night = (getResources().getConfiguration().uiMode & android.content.res.Configuration.UI_MODE_NIGHT_MASK)
                == android.content.res.Configuration.UI_MODE_NIGHT_YES;
        int pageBg = night ? 0xFF1B1612 : 0xFFF7F1E8;
        getWindow().setStatusBarColor(pageBg);
        getWindow().setNavigationBarColor(night ? 0xFF26201B : 0xFFFFFFFF);
        if (Build.VERSION.SDK_INT >= 30 && getWindow().getInsetsController() != null) {
            int light = android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
                    | android.view.WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
            getWindow().getInsetsController().setSystemBarsAppearance(night ? 0 : light, light);
        }

        web = new WebView(this);
        web.setBackgroundColor(pageBg);
        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setSupportZoom(false);            // the UI is a fixed-scale app, not a page
        s.setBuiltInZoomControls(false);
        s.setDisplayZoomControls(false);
        s.setAllowFileAccess(false);
        s.setAllowContentAccess(false);
        web.setWebViewClient(new WebViewClient());
        web.addJavascriptInterface(new Bridge(), "Native");
        setContentView(web);
        web.loadUrl("file:///android_asset/index.html");
        handleShortcut(getIntent());
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        handleShortcut(intent);
    }

    @Override
    protected void onResume() {
        super.onResume();
        if (overlayPending) {
            overlayPending = false;
            if (Settings.canDrawOverlays(this)) OverlayService.start(this);
            else Toast.makeText(this, "没有获得悬浮窗权限", Toast.LENGTH_SHORT).show();
        }
        if (web != null) web.postDelayed(this::notifyOverlay, 300);
        if (web != null) web.evaluateJavascript("window.onAppResume && onAppResume()", null);
    }

    private void loadConfig() {
        try {
            tuya = Tuya.load(this);
            configError = null;
        } catch (Exception e) {
            tuya = null;
            configError = e.getMessage();
        }
    }

    /** Set when we sent the user to the overlay-permission screen. */
    private boolean overlayPending = false;

    private void toggleOverlay() {
        if (OverlayService.running) {
            OverlayService.stop(this);
            notifyOverlay();
            return;
        }
        if (tuya == null) {
            Toast.makeText(this, configError, Toast.LENGTH_LONG).show();
            return;
        }
        if (Build.VERSION.SDK_INT >= 33
                && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            // Only for the "关闭悬浮窗" notification; the overlay works without it.
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, 1);
        }
        if (!Settings.canDrawOverlays(this)) {
            overlayPending = true;
            Toast.makeText(this, "请允许「喂食器」显示在其他应用上层，然后返回", Toast.LENGTH_LONG).show();
            startActivity(new Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                    Uri.parse("package:" + getPackageName())));
            return;
        }
        OverlayService.start(this);
        web.postDelayed(this::notifyOverlay, 300);
    }

    private void notifyOverlay() {
        web.evaluateJavascript("window.onOverlayChanged && onOverlayChanged()", null);
    }

    private void handleShortcut(Intent intent) {
        if (intent == null || !"local.feeder.FEED".equals(intent.getAction())) return;
        String v = intent.getStringExtra("portions");
        intent.setAction(Intent.ACTION_MAIN); // don't re-run on recreate
        final int n;
        try { n = Integer.parseInt(v == null ? "1" : v); } catch (NumberFormatException e) { return; }
        if (tuya == null) {
            Toast.makeText(this, configError, Toast.LENGTH_LONG).show();
            return;
        }
        pool.execute(() -> {
            String msg;
            try {
                JSONObject r = tuya.feed(n);
                msg = r.optBoolean("success") ? "已下发：喂食 " + n + " 份"
                        : "喂食失败: " + r.optInt("code") + " " + r.optString("msg");
            } catch (Exception e) {
                msg = "喂食失败: " + e.getMessage();
            }
            final String m = msg;
            runOnUiThread(() -> {
                Toast.makeText(this, m, Toast.LENGTH_LONG).show();
                web.evaluateJavascript("window.onFedFromShortcut && onFedFromShortcut()", null);
            });
        });
    }

    private void reply(String id, String json) {
        String js = "window.__reply(" + JSONObject.quote(id) + "," + JSONObject.quote(json) + ")";
        runOnUiThread(() -> web.evaluateJavascript(js, null));
    }

    final class Bridge {
        @JavascriptInterface
        public String deviceId() { return tuya == null ? "" : tuya.deviceId; }

        @JavascriptInterface
        public String configError() { return configError == null ? "" : configError; }

        /** Async signed request; result goes back through window.__reply(id, json). */
        @JavascriptInterface
        public void call(String id, String method, String path, String queryJson, String body) {
            pool.execute(() -> {
                try {
                    if (tuya == null) throw new Exception(configError);
                    TreeMap<String, String> q = new TreeMap<>();
                    if (queryJson != null && !queryJson.isEmpty()) {
                        JSONObject o = new JSONObject(queryJson);
                        for (Iterator<String> it = o.keys(); it.hasNext(); ) {
                            String k = it.next();
                            q.put(k, String.valueOf(o.get(k)));
                        }
                    }
                    JSONObject r = tuya.call(method, path, q,
                            body == null || body.isEmpty() ? null : body);
                    reply(id, r.toString());
                } catch (Exception e) {
                    JSONObject err = new JSONObject();
                    try { err.put("success", false).put("msg", String.valueOf(e.getMessage())); }
                    catch (Exception ignored) { }
                    reply(id, err.toString());
                }
            });
        }

        /** Feed archive; with sync=true merges the latest cloud logs first. Async via __reply. */
        @JavascriptInterface
        public void history(String id, boolean sync) {
            pool.execute(() -> {
                try {
                    JSONObject h = History.load(MainActivity.this);
                    if (sync) {
                        if (tuya == null) throw new Exception(configError);
                        h = History.sync(MainActivity.this, tuya);
                    }
                    reply(id, h.toString());
                } catch (Exception e) {
                    JSONObject err = new JSONObject();
                    try { err.put("error", String.valueOf(e.getMessage())); } catch (Exception ignored) { }
                    reply(id, err.toString());
                }
            });
        }

        @JavascriptInterface
        public boolean overlayRunning() { return OverlayService.running; }

        @JavascriptInterface
        public void toggleOverlay() { runOnUiThread(MainActivity.this::toggleOverlay); }

        @JavascriptInterface
        public void toast(String text) {
            runOnUiThread(() -> Toast.makeText(MainActivity.this, text, Toast.LENGTH_SHORT).show());
        }
    }
}
