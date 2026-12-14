package sa.gdxora.app;

import android.os.Bundle;

import com.getcapacitor.BridgeActivity;

public class MainActivity extends BridgeActivity {
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        // local plugin (not an npm package): register before the bridge starts
        registerPlugin(GdxPunchPlugin.class);
        super.onCreate(savedInstanceState);
    }
}
