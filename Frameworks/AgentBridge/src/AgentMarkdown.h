// Renders an agent's Markdown reply for the chat transcript: headings,
// lists, block quotes, fenced code and tables (kept monospaced) line by line,
// and inline emphasis, code, strikethrough and links through Foundation's
// inline Markdown parser.
//
// The result has exactly one line per source line, so a reply that is still
// streaming can be rendered again as it grows; an unclosed code fence runs to
// the end.

NSAttributedString* AgentMarkdownAttributedString (NSString* markdown, NSFont* font);
