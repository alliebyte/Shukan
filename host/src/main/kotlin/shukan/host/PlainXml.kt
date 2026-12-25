// SPDX-License-Identifier: MPL-2.0
package shukan.host

import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException

/**
 * Reads the elements of a plain XML file, such as an extension's manifest. The JDK's parser needs
 * 200 classes for it.
 *
 * It knows only part of XML and gives up on everything else (DTDs, entities, CDATA, processing
 * instructions, unusual characters) and on every mistake, so the JDK's parser decides about those.
 */
internal object PlainXml {
    class Element(val name: String, val attributes: Map<String, String>)

    /** The elements in the order they start, the root first; null if the file needs a real parser. */
    fun elements(bytes: ByteArray): List<Element>? {
        if (bytes.size > MAX_BYTES) return null
        val text =
            try {
                Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes)).toString()
            } catch (e: CharacterCodingException) {
                return null
            }
        return Reader(text).elements()
    }

    private const val MAX_BYTES = 64 * 1024
    private const val MAX_DEPTH = 32
    private const val MAX_NAME = 200
    private val DECLARATION = Regex("""<\?xml version="1\.0"(?: encoding="(?:utf|UTF)-8")?(?: standalone="(?:yes|no)")? ?\?>""")

    private class Reader(private val text: String) {
        private var at = 0
        private val found = ArrayList<Element>()

        fun elements(): List<Element>? {
            DECLARATION.matchAt(text, 0)?.let { at = it.value.length }
            val open = ArrayList<String>()
            while (true) {
                if (!skipText(inside = open.isNotEmpty())) return null
                if (at == text.length) return found.takeIf { open.isEmpty() && it.isNotEmpty() }
                // At a "<".
                when {
                    text.startsWith("<!--", at) -> if (!skipComment()) return null
                    text.startsWith("</", at) -> {
                        at += 2
                        val name = name() ?: return null
                        if (open.removeLastOrNull() != name) return null
                        skipSpace()
                        if (!skip('>')) return null
                    }
                    else -> {
                        at++
                        // Only one root.
                        if (open.isEmpty() && found.isNotEmpty() || open.size == MAX_DEPTH) return null
                        val name = name() ?: return null
                        found += Element(name, attributes() ?: return null)
                        if (skip('/')) {
                            if (!skip('>')) return null
                        } else {
                            if (!skip('>')) return null
                            open += name
                        }
                    }
                }
            }
        }

        /** Moves to the next "<" or the end. Outside the root there is only white space. */
        private fun skipText(inside: Boolean): Boolean {
            while (at < text.length && text[at] != '<') {
                val c = text[at]
                if (!isSpace(c) && (!inside || !isPlain(c) || c == '&' || c == ']')) return false
                at++
            }
            return true
        }

        private fun skipComment(): Boolean {
            val end = text.indexOf("--", at + 4)
            if (end < 0 || !text.startsWith("-->", end)) return false
            for (i in at until end) {
                if (!isSpace(text[i]) && !isPlain(text[i]) && text[i] !in '\u00A0'..'\u2027') return false
            }
            at = end + 3
            return true
        }

        private fun attributes(): Map<String, String>? {
            val attributes = LinkedHashMap<String, String>()
            while (true) {
                val spaced = skipSpace()
                if (at == text.length) return null
                if (text[at] == '>' || text[at] == '/') return attributes
                if (!spaced) return null
                val name = name() ?: return null
                skipSpace()
                if (!skip('=')) return null
                skipSpace()
                if (!skip('"')) return null
                val start = at
                while (at < text.length && text[at] != '"') {
                    if (!isPlain(text[at]) || text[at] == '<' || text[at] == '&') return null
                    at++
                }
                val value = text.substring(start, at)
                if (!skip('"') || attributes.put(name, value) != null) return null
            }
        }

        private fun name(): String? {
            val start = at
            while (at < text.length) {
                val c = text[at]
                val letter = c in 'a'..'z' || c in 'A'..'Z' || c == '_'
                if (!letter && (at == start || (c !in '0'..'9' && c != '-' && c != '.' && c != ':'))) break
                at++
            }
            return if (at - start in 1..MAX_NAME) text.substring(start, at) else null
        }

        private fun skipSpace(): Boolean {
            val start = at
            while (at < text.length && isSpace(text[at])) at++
            return at > start
        }

        private fun skip(c: Char): Boolean {
            if (at == text.length || text[at] != c) return false
            at++
            return true
        }

        private fun isSpace(c: Char) = c == ' ' || c == '\n' || c == '\t'

        private fun isPlain(c: Char) = c in ' '..'~'
    }
}
