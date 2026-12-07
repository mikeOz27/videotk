package io.github.mikeoz27.videotk;

import android.content.Intent;
import android.os.Bundle;
import android.webkit.WebView;
import com.getcapacitor.BridgeActivity;
import org.json.JSONObject;

// "Compartir → VideoTk": el link compartido se pasa a la página (window.videotkShared),
// que abre "Nuevo video" con el link ya pegado.
public class MainActivity extends BridgeActivity {
    private String pendingShare = null;

    @Override
    public void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        pendingShare = sharedText(getIntent());
        if (pendingShare != null) deliverWhenReady(0);
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        String text = sharedText(intent);
        if (text != null) {
            pendingShare = text;
            deliverWhenReady(0);
        }
    }

    private static String sharedText(Intent intent) {
        if (intent == null || !Intent.ACTION_SEND.equals(intent.getAction())) return null;
        CharSequence text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT);
        if (text == null) text = intent.getCharSequenceExtra(Intent.EXTRA_SUBJECT);
        return text == null ? null : text.toString();
    }

    // Espera a que la página cargue (hasta ~15 s) y le entrega el link.
    private void deliverWhenReady(int attempt) {
        if (pendingShare == null || bridge == null) return;
        WebView webView = bridge.getWebView();
        if (webView == null) return;
        webView.postDelayed(() -> {
            if (pendingShare == null) return;
            String text = JSONObject.quote(pendingShare);
            webView.evaluateJavascript(
                "(function(){ if (typeof window.videotkShared === 'function') { window.videotkShared(" + text + "); return 'ok'; } return 'no'; })()",
                (result) -> {
                    if (result != null && result.contains("ok")) pendingShare = null;
                    else if (attempt < 30) deliverWhenReady(attempt + 1);
                });
        }, attempt == 0 ? 300 : 500);
    }
}
