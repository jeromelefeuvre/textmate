#import "../src/AgentMarkdown.h"

static NSFont* BaseFont ()
{
	return [NSFont systemFontOfSize:13];
}

static NSFont* FontAt (NSAttributedString* string, NSString* substring)
{
	NSRange range = [string.string rangeOfString:substring];
	return range.location == NSNotFound ? nil : [string attribute:NSFontAttributeName atIndex:range.location effectiveRange:NULL];
}

void test_markdown_keeps_one_line_per_source_line ()
{
	NSString* source = @"# Title\n\nSome **bold** text\n- item\n```\ncode\n```\nend";
	NSAttributedString* rendered = AgentMarkdownAttributedString(source, BaseFont());
	OAK_ASSERT_EQ([rendered.string componentsSeparatedByString:@"\n"].count, [source componentsSeparatedByString:@"\n"].count);
}

void test_markdown_inline_styles ()
{
	NSAttributedString* rendered = AgentMarkdownAttributedString(@"a **bold** and *slanted* and `code` here", BaseFont());
	OAK_ASSERT([rendered.string isEqualToString:@"a bold and slanted and code here"]);
	OAK_ASSERT(FontAt(rendered, @"bold").fontDescriptor.symbolicTraits & NSFontDescriptorTraitBold);
	OAK_ASSERT(FontAt(rendered, @"slanted").fontDescriptor.symbolicTraits & NSFontDescriptorTraitItalic);
	OAK_ASSERT(FontAt(rendered, @"code").fontDescriptor.symbolicTraits & NSFontDescriptorTraitMonoSpace);
	OAK_ASSERT(!(FontAt(rendered, @"here").fontDescriptor.symbolicTraits & NSFontDescriptorTraitBold));
}

void test_markdown_links ()
{
	NSAttributedString* rendered = AgentMarkdownAttributedString(@"see [the docs](https://example.com/x)", BaseFont());
	OAK_ASSERT([rendered.string isEqualToString:@"see the docs"]);
	NSRange range = [rendered.string rangeOfString:@"docs"];
	id link = [rendered attribute:NSLinkAttributeName atIndex:range.location effectiveRange:NULL];
	OAK_ASSERT([[link description] isEqualToString:@"https://example.com/x"]);
}

void test_markdown_headings_and_lists ()
{
	NSAttributedString* rendered = AgentMarkdownAttributedString(@"## Plan\n- first\n  - nested\n2. second", BaseFont());
	NSArray* lines = [rendered.string componentsSeparatedByString:@"\n"];
	OAK_ASSERT([lines[0] isEqualToString:@"Plan"]);
	OAK_ASSERT([lines[1] isEqualToString:@"\u2022\tfirst"]);
	OAK_ASSERT([lines[2] isEqualToString:@"\u2022\tnested"]);
	OAK_ASSERT([lines[3] isEqualToString:@"2.\tsecond"]);
	OAK_ASSERT(FontAt(rendered, @"Plan").pointSize > 13);

	NSRange nested = [rendered.string rangeOfString:@"nested"];
	NSParagraphStyle* style = [rendered attribute:NSParagraphStyleAttributeName atIndex:nested.location effectiveRange:NULL];
	OAK_ASSERT(style.headIndent > 14);
}

void test_markdown_code_fence ()
{
	NSAttributedString* rendered = AgentMarkdownAttributedString(@"```swift\nlet **x** = 1\n```\nafter **bold**", BaseFont());
	NSArray* lines = [rendered.string componentsSeparatedByString:@"\n"];
	OAK_ASSERT([lines[0] isEqualToString:@"swift"]);
	OAK_ASSERT([lines[1] isEqualToString:@"let **x** = 1"]); // no inline Markdown in code
	OAK_ASSERT([lines[3] isEqualToString:@"after bold"]);
	OAK_ASSERT(FontAt(rendered, @"let").fontDescriptor.symbolicTraits & NSFontDescriptorTraitMonoSpace);

	NSParagraphStyle* style = [rendered attribute:NSParagraphStyleAttributeName atIndex:[rendered.string rangeOfString:@"let"].location effectiveRange:NULL];
	OAK_ASSERT_EQ(style.textBlocks.count, 1);
}

void test_markdown_unclosed_fence_runs_to_end ()
{
	NSAttributedString* rendered = AgentMarkdownAttributedString(@"```\nstill **code**", BaseFont());
	OAK_ASSERT([[rendered.string componentsSeparatedByString:@"\n"][1] isEqualToString:@"still **code**"]);
}

// A text block without a width lays its text out one letter per line.
void test_markdown_code_block_spans_the_width ()
{
	NSAttributedString* rendered = AgentMarkdownAttributedString(@"```\nls -la /usr/local/bin\n```", BaseFont());
	NSTextStorage* storage = [[NSTextStorage alloc] initWithAttributedString:rendered];
	NSLayoutManager* layoutManager = [NSLayoutManager new];
	NSTextContainer* container = [[NSTextContainer alloc] initWithSize:NSMakeSize(400, 1e7)];
	[layoutManager addTextContainer:container];
	[storage addLayoutManager:layoutManager];
	[layoutManager ensureLayoutForTextContainer:container];

	NSUInteger glyph = [layoutManager glyphIndexForCharacterAtIndex:[rendered.string rangeOfString:@"ls"].location];
	NSRect line = [layoutManager lineFragmentUsedRectForGlyphAtIndex:glyph effectiveRange:NULL];
	OAK_ASSERT(NSWidth(line) > 100);
}
