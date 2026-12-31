// Nvidiator Android: how much of a say all reading is described before the first word.
// Part of Nvidiator Android, an unofficial port of NVDA to Android.
// Not affiliated with NV Access. Covered by the GNU General Public License, version 2.
//
// Describing a stop is a synchronous call into Python, and a long page has hundreds of stops. Done
// all up front, the reader said nothing at all until the last one was described, so a long
// document was a long silence before its first word (upstream issue 6, item 1).
//
// The rule is the one the service already follows: a small head of stops is described now, so the
// first word arrives as fast as it always did, and the rest are described while the reading is
// going. The head is what keeps the ordinary case ordinary - a screen with three stops or fewer is
// described in full and deferred by nothing - so this class exists to hold that, and the JVM tests
// hold it (tests/java).
package com.irondonkey.nvidiator;

final class SayAllHead {
	private SayAllHead() {}

	/** The stops described before anything is spoken. Small on purpose: the first word must not
	 *  wait for the page. A screen with this many stops or fewer is described in full up front. */
	static final int HEAD = 3;

	/** How many of {@code size} stops are described before the reading starts. */
	static int first(int size) {
		if (size <= 0) return 0;
		return Math.min(HEAD, size);
	}

	/** Whether any stop has to be described while the reading runs. False for an ordinary screen,
	 *  which is the case that must not slow down. */
	static boolean defers(int size) {
		return size > HEAD;
	}
}
