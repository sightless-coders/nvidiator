// Nvidiator Android: debug builds only.
//
// A screen for one question: does the reader see a view that the app itself marks as not important
// to accessibility? TalkBack asks the platform for those (flagIncludeNotImportantViews) and this
// reader did not, so views an app marks that way were pruned before the reader was handed the tree
// and a blind user could not reach them at all.
//
// Two lines of text, one ordinary and one marked importantForAccessibility="no". The ordinary one
// is the control: if the dump does not hold it either, the dump read the wrong screen and says
// nothing about the flag. tools/emulator-not-important-check.sh is the check.
//
// Exists only in the debug variant, like the trampoline and for the same reason: a device test has
// to start it by intent, and the release build carries no such door.
// Not affiliated with or endorsed by NV Access. Licensed under the GNU GPL version 2.
package com.irondonkey.nvidiator;

import android.app.Activity;
import android.os.Bundle;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.TextView;

public class NotImportantProbeActivity extends Activity {
    /** The control: a view nothing marks, so any tree of this screen holds it. */
    public static final String IMPORTANT_TEXT = "probe ordinary text";
    /** The view under test: marked not important to accessibility by the app itself. */
    public static final String HIDDEN_TEXT = "probe not important text";

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        setTitle("Not important probe");
        LinearLayout column = new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);

        TextView ordinary = new TextView(this);
        ordinary.setText(IMPORTANT_TEXT);
        column.addView(ordinary);

        TextView hidden = new TextView(this);
        hidden.setText(HIDDEN_TEXT);
        hidden.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        column.addView(hidden);

        setContentView(column);
    }
}
