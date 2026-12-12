// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.text.Html. fromHtml gives the text Android would show, with Android's line breaks
// (<br> one, paragraphs and other blocks two in the legacy mode, one in the compact mode), but no
// styling spans: the host only uses the text to measure and draw it.
package android.text;

import org.jsoup.Jsoup;
import org.jsoup.nodes.Element;
import org.jsoup.nodes.Node;
import org.jsoup.nodes.TextNode;

public class Html {
    public static final int TO_HTML_PARAGRAPH_LINES_CONSECUTIVE = 0x00000000;
    public static final int TO_HTML_PARAGRAPH_LINES_INDIVIDUAL = 0x00000001;
    public static final int FROM_HTML_SEPARATOR_LINE_BREAK_PARAGRAPH = 0x00000001;
    public static final int FROM_HTML_SEPARATOR_LINE_BREAK_HEADING = 0x00000002;
    public static final int FROM_HTML_SEPARATOR_LINE_BREAK_LIST_ITEM = 0x00000004;
    public static final int FROM_HTML_SEPARATOR_LINE_BREAK_LIST = 0x00000008;
    public static final int FROM_HTML_SEPARATOR_LINE_BREAK_DIV = 0x00000010;
    public static final int FROM_HTML_SEPARATOR_LINE_BREAK_BLOCKQUOTE = 0x00000020;
    public static final int FROM_HTML_OPTION_USE_CSS_COLORS = 0x00000100;
    public static final int FROM_HTML_MODE_LEGACY = 0x00000000;
    public static final int FROM_HTML_MODE_COMPACT = 0x0000003F;

    private Html() {}

    @Deprecated
    public static Spanned fromHtml(String source) {
        return fromHtml(source, FROM_HTML_MODE_LEGACY);
    }

    public static Spanned fromHtml(String source, int flags) {
        StringBuilder out = new StringBuilder();
        if (source != null) {
            Element body = Jsoup.parseBodyFragment(source).body();
            for (Node child : body.childNodes()) {
                append(child, flags, out);
            }
        }
        return new SpannedString(out.toString());
    }

    private static int separator(String tag, int flags) {
        int flag;
        switch (tag) {
            case "p": flag = FROM_HTML_SEPARATOR_LINE_BREAK_PARAGRAPH; break;
            case "h1": case "h2": case "h3": case "h4": case "h5": case "h6":
                flag = FROM_HTML_SEPARATOR_LINE_BREAK_HEADING; break;
            case "li": flag = FROM_HTML_SEPARATOR_LINE_BREAK_LIST_ITEM; break;
            case "ul": case "ol": flag = FROM_HTML_SEPARATOR_LINE_BREAK_LIST; break;
            case "div": flag = FROM_HTML_SEPARATOR_LINE_BREAK_DIV; break;
            case "blockquote": flag = FROM_HTML_SEPARATOR_LINE_BREAK_BLOCKQUOTE; break;
            default: return 0;
        }
        return (flags & flag) != 0 ? 1 : 2;
    }

    private static void append(Node node, int flags, StringBuilder out) {
        if (node instanceof TextNode) {
            String text = ((TextNode) node).getWholeText().replaceAll("[ \\t\\n\\r\\f]+", " ");
            if (text.startsWith(" ") && (out.length() == 0 || out.charAt(out.length() - 1) == '\n'
                || out.charAt(out.length() - 1) == ' ')) {
                text = text.substring(1);
            }
            out.append(text);
            return;
        }
        if (!(node instanceof Element)) {
            return;
        }
        String tag = ((Element) node).normalName();
        if (tag.equals("br")) {
            out.append('\n');
            return;
        }
        if (tag.equals("script") || tag.equals("style")) {
            return;
        }
        int lines = separator(tag, flags);
        if (lines > 0) {
            breakLines(out, lines);
        }
        for (Node child : node.childNodes()) {
            append(child, flags, out);
        }
        if (lines > 0) {
            breakLines(out, lines);
        }
    }

    /** Ends the text with at least `lines` line breaks (nothing at the very start). */
    private static void breakLines(StringBuilder out, int lines) {
        if (out.length() == 0) {
            return;
        }
        int have = 0;
        for (int i = out.length() - 1; i >= 0 && out.charAt(i) == '\n'; i--) {
            have++;
        }
        for (; have < lines; have++) {
            out.append('\n');
        }
    }

    public static String escapeHtml(CharSequence text) {
        // By code point, so a character outside the BMP is one reference, not two halves.
        StringBuilder out = new StringBuilder();
        String s = text.toString();
        for (int i = 0; i < s.length(); ) {
            int c = s.codePointAt(i);
            i += Character.charCount(c);
            if (c == '<') out.append("&lt;");
            else if (c == '>') out.append("&gt;");
            else if (c == '&') out.append("&amp;");
            else if (c > 0x7E || c < ' ') out.append("&#").append(c).append(';');
            else if (c == ' ' && i < s.length() && s.charAt(i) == ' ') out.append("&nbsp;");
            else out.append((char) c);
        }
        return out.toString();
    }
}
