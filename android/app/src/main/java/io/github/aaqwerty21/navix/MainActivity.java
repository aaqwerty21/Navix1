package io.github.aaqwerty21.navix;

import android.Manifest;
import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.speech.RecognizerIntent;
import android.speech.tts.TextToSpeech;
import android.speech.tts.UtteranceProgressListener;
import android.util.Log;
import android.view.WindowManager;
import android.webkit.ConsoleMessage;
import android.webkit.GeolocationPermissions;
import android.webkit.JavascriptInterface;
import android.webkit.PermissionRequest;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;

import org.json.JSONObject;

import java.util.ArrayList;
import java.util.Locale;

/**
 * Navix as a standalone app: the web app runs in the app's own WebView (no Chrome needed).
 * Native bridges: text-to-speech, speech input, keep-screen-on.
 */
public class MainActivity extends Activity implements TextToSpeech.OnInitListener {
    static final String HOST = "aaqwerty21.github.io";
    static final String START = "https://" + HOST + "/Navix1/index.html";
    static final int RQ_LOC = 1, RQ_CAM = 2, RQ_STT = 3;

    WebView web;
    TextToSpeech tts;
    volatile boolean ttsReady = false;
    GeolocationPermissions.Callback geoCb;
    String geoOrigin;
    PermissionRequest camReq;
    int sttId = 0;

    @Override
    protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        getWindow().setStatusBarColor(Color.parseColor("#070B16"));
        getWindow().setNavigationBarColor(Color.parseColor("#070B16"));

        web = new WebView(this);
        web.setBackgroundColor(Color.parseColor("#070B16"));
        setContentView(web);

        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setDatabaseEnabled(true);
        s.setGeolocationEnabled(true);
        s.setMediaPlaybackRequiresUserGesture(false);
        s.setUseWideViewPort(true);
        s.setLoadWithOverviewMode(true);
        s.setTextZoom(100);
        s.setSupportZoom(false);
        s.setCacheMode(WebSettings.LOAD_DEFAULT);
        s.setAllowFileAccess(false);
        s.setAllowContentAccess(false);
        s.setJavaScriptCanOpenWindowsAutomatically(false);
        s.setUserAgentString(s.getUserAgentString() + " NavixApp/3");

        web.addJavascriptInterface(new Bridge(), "NavixNative");

        web.setWebViewClient(new WebViewClient() {
            @Override
            public boolean shouldOverrideUrlLoading(WebView v, WebResourceRequest r) {
                Uri u = r.getUrl();
                if (HOST.equals(u.getHost()) && "https".equals(u.getScheme())) return false;
                openOutside(u.toString(), null);
                return true;
            }

            @Override
            public void onReceivedError(WebView v, WebResourceRequest r, WebResourceError e) {
                if (r.isForMainFrame()) {
                    v.loadDataWithBaseURL("https://" + HOST + "/", offlinePage(), "text/html", "utf-8", null);
                }
            }
        });

        web.setWebChromeClient(new WebChromeClient() {
            @Override
            public void onGeolocationPermissionsShowPrompt(String origin, GeolocationPermissions.Callback cb) {
                if (has(Manifest.permission.ACCESS_FINE_LOCATION) || has(Manifest.permission.ACCESS_COARSE_LOCATION)) {
                    cb.invoke(origin, true, true);
                } else {
                    geoCb = cb;
                    geoOrigin = origin;
                    requestPermissions(new String[]{Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION}, RQ_LOC);
                }
            }

            @Override
            public void onPermissionRequest(PermissionRequest req) {
                boolean wantsCam = false;
                for (String r : req.getResources()) if (PermissionRequest.RESOURCE_VIDEO_CAPTURE.equals(r)) wantsCam = true;
                if (!wantsCam) { req.deny(); return; }
                if (has(Manifest.permission.CAMERA)) {
                    req.grant(new String[]{PermissionRequest.RESOURCE_VIDEO_CAPTURE});
                } else {
                    camReq = req;
                    requestPermissions(new String[]{Manifest.permission.CAMERA}, RQ_CAM);
                }
            }

            @Override
            public boolean onConsoleMessage(ConsoleMessage m) {
                Log.i("NavixWeb", m.messageLevel() + " " + m.message());
                return true;
            }
        });

        tts = new TextToSpeech(this, this);

        if (saved != null) web.restoreState(saved);
        else web.loadUrl(START);
    }

    boolean has(String p) {
        return checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED;
    }

    @Override
    public void onRequestPermissionsResult(int rq, String[] perms, int[] res) {
        boolean ok = res.length > 0 && res[0] == PackageManager.PERMISSION_GRANTED;
        if (rq == RQ_LOC && geoCb != null) { geoCb.invoke(geoOrigin, ok, ok); geoCb = null; }
        if (rq == RQ_CAM && camReq != null) {
            if (ok) camReq.grant(new String[]{PermissionRequest.RESOURCE_VIDEO_CAPTURE});
            else camReq.deny();
            camReq = null;
        }
    }

    @Override
    protected void onSaveInstanceState(Bundle out) {
        super.onSaveInstanceState(out);
        web.saveState(out);
    }

    @Override
    public void onBackPressed() {
        if (web.canGoBack()) web.goBack();
        else super.onBackPressed();
    }

    @Override
    protected void onResume() {
        super.onResume();
        web.onResume();
        js("window.checkUpdate&&checkUpdate(false)");
    }

    /** Opens a link in another app (Telegram, browser). Tries the app link first, then the web link. */
    boolean openOutside(String first, String fallback) {
        for (String url : new String[]{first, fallback}) {
            if (url == null || url.isEmpty()) continue;
            String scheme = Uri.parse(url).getScheme();
            if (scheme == null || !(scheme.equals("https") || scheme.equals("http") || scheme.equals("tg") || scheme.equals("mailto"))) continue;
            try {
                Intent i = new Intent(Intent.ACTION_VIEW, Uri.parse(url));
                i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                startActivity(i);
                return true;
            } catch (Exception ignored) { }
        }
        return false;
    }

    @Override
    protected void onPause() { web.onPause(); super.onPause(); }

    @Override
    protected void onDestroy() {
        try { tts.shutdown(); } catch (Exception ignored) { }
        web.destroy();
        super.onDestroy();
    }

    // ---------- text to speech ----------
    @Override
    public void onInit(int status) {
        ttsReady = status == TextToSpeech.SUCCESS;
        if (!ttsReady) return;
        tts.setOnUtteranceProgressListener(new UtteranceProgressListener() {
            @Override public void onStart(String id) { js("window.__nxTts&&__nxTts(" + id + ",'start')"); }
            @Override public void onDone(String id) { js("window.__nxTts&&__nxTts(" + id + ",'end')"); }
            @Override public void onError(String id) { js("window.__nxTts&&__nxTts(" + id + ",'synthesis-failed')"); }
            @Override public void onStop(String id, boolean interrupted) { js("window.__nxTts&&__nxTts(" + id + ",'interrupted')"); }
        });
    }

    void js(final String code) {
        runOnUiThread(() -> { try { web.evaluateJavascript(code, null); } catch (Exception ignored) { } });
    }

    static String offlinePage() {
        return "<!doctype html><html dir=rtl><meta name=viewport content='width=device-width,initial-scale=1'>"
            + "<body style='margin:0;background:#070B16;color:#fff;font-family:sans-serif;display:flex;flex-direction:column;"
            + "align-items:center;justify-content:center;height:100vh;text-align:center;gap:16px'>"
            + "<div style='font-size:54px'>🧭</div><div style='font-size:22px;font-weight:800'>Navix</div>"
            + "<div style='opacity:.8;padding:0 30px'>ما بيه إنترنت. اتصل بالإنترنت أول مرة حتى يتحمّل Navix، وبعدها يشتغل بدون نت.</div>"
            + "<button onclick=\"location.href='" + START + "'\" style='margin-top:10px;padding:14px 28px;border:0;border-radius:14px;"
            + "background:#2F7BFF;color:#fff;font-size:17px;font-weight:700'>إعادة المحاولة</button></body></html>";
    }

    class Bridge {
        @JavascriptInterface public boolean ttsReady() { return ttsReady; }

        @JavascriptInterface public String version() { return "3"; }

        @JavascriptInterface
        public void openUrl(final String url, final String fallback) {
            runOnUiThread(() -> {
                if (!openOutside(url, fallback)) js("window.toast&&toast('Telegram?')");
            });
        }

        @JavascriptInterface
        public void speak(int id, String text, String lang, float rate, float vol) {
            if (!ttsReady) { js("window.__nxTts&&__nxTts(" + id + ",'synthesis-unavailable')"); return; }
            Locale loc = Locale.forLanguageTag(lang == null || lang.isEmpty() ? "ar" : lang);
            int r = tts.setLanguage(loc);
            if (r < 0 && loc.getLanguage().equals("ar")) r = tts.setLanguage(new Locale("ar"));
            if (r < 0) { js("window.__nxTts&&__nxTts(" + id + ",'language-unavailable')"); return; }
            tts.setSpeechRate(Math.max(0.5f, Math.min(2f, rate)));
            Bundle b = new Bundle();
            b.putFloat(TextToSpeech.Engine.KEY_PARAM_VOLUME, Math.max(0f, Math.min(1f, vol)));
            tts.speak(text, TextToSpeech.QUEUE_ADD, b, String.valueOf(id));
        }

        @JavascriptInterface public void stop() { if (ttsReady) tts.stop(); }

        @JavascriptInterface public boolean isSpeaking() { return ttsReady && tts.isSpeaking(); }

        @JavascriptInterface
        public void installVoices() {
            runOnUiThread(() -> {
                try { startActivity(new Intent(TextToSpeech.Engine.ACTION_INSTALL_TTS_DATA)); } catch (Exception ignored) { }
            });
        }

        @JavascriptInterface
        public void listen(final int id, final String lang) {
            runOnUiThread(() -> {
                sttId = id;
                Intent i = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
                i.putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM);
                i.putExtra(RecognizerIntent.EXTRA_LANGUAGE, lang);
                i.putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1);
                i.putExtra(RecognizerIntent.EXTRA_PROMPT, lang.startsWith("ar") ? "وين تريد تروح؟" : "Where to?");
                try {
                    startActivityForResult(i, RQ_STT);
                    js("window.__nxStt&&__nxStt(" + id + ",'start')");
                } catch (ActivityNotFoundException e) {
                    js("window.__nxStt&&(__nxStt(" + id + ",'service-not-allowed'),__nxStt(" + id + ",'end'))");
                }
            });
        }

        @JavascriptInterface
        public void keepAwake(final boolean on) {
            runOnUiThread(() -> {
                if (on) getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                else getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
            });
        }
    }

    @Override
    protected void onActivityResult(int rq, int code, Intent data) {
        super.onActivityResult(rq, code, data);
        if (rq != RQ_STT) return;
        int id = sttId;
        ArrayList<String> res = (code == RESULT_OK && data != null) ? data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS) : null;
        if (res != null && !res.isEmpty()) {
            js("window.__nxStt&&__nxStt(" + id + ",'result'," + JSONObject.quote(res.get(0)) + ")");
        } else {
            js("window.__nxStt&&__nxStt(" + id + ",'no-speech')");
        }
        js("window.__nxStt&&__nxStt(" + id + ",'end')");
    }
}
