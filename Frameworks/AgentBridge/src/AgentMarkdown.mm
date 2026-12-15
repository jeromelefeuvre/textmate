#import "AgentMarkdown.h"

static NSRegularExpression* Regex (NSString* pattern)
{
	return [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
}

static NSTextCheckingResult* Match (NSRegularExpression* regex, NSString* line)
{
	return [regex firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
}

static NSString* Group (NSTextCheckingResult* match, NSUInteger index, NSString* line)
{
	NSRange range = [match rangeAtIndex:index];
	return range.location == NSNotFound ? @"" : [line substringWithRange:range];
}

static NSFont* FontWithTraits (NSFont* font, NSFontDescriptorSymbolicTraits traits)
{
	NSFontDescriptor* descriptor = [font.fontDescriptor fontDescriptorWithSymbolicTraits:font.fontDescriptor.symbolicTraits | traits];
	return [NSFont fontWithDescriptor:descriptor size:font.pointSize] ?: font;
}

static NSFont* CodeFont (NSFont* font)
{
	return [NSFont monospacedSystemFontOfSize:font.pointSize - 1 weight:NSFontWeightRegular];
}

// Emphasis, strong, code, strikethrough and links in one line.
static NSAttributedString* InlineMarkdown (NSString* text, NSFont* font, NSColor* color)
{
	NSDictionary* base = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: color };
	NSAttributedStringMarkdownParsingOptions* options = [NSAttributedStringMarkdownParsingOptions new];
	options.interpretedSyntax = NSAttributedStringMarkdownInterpretedSyntaxInlineOnlyPreservingWhitespace;
	options.failurePolicy     = NSAttributedStringMarkdownParsingFailureReturnPartiallyParsedIfPossible;
	NSAttributedString* parsed = [[NSAttributedString alloc] initWithMarkdownString:text options:options baseURL:nil error:nil];
	if(!parsed)
		return [[NSAttributedString alloc] initWithString:text attributes:base];

	NSMutableAttributedString* result = [[NSMutableAttributedString alloc] initWithString:parsed.string attributes:base];
	[parsed enumerateAttributesInRange:NSMakeRange(0, parsed.length) options:0 usingBlock:^(NSDictionary<NSAttributedStringKey, id>* attributes, NSRange range, BOOL* stop){
		NSInlinePresentationIntent intent = (NSInlinePresentationIntent)[attributes[NSInlinePresentationIntentAttributeName] unsignedIntegerValue];
		NSFont* runFont = font;
		if(intent & NSInlinePresentationIntentCode)
		{
			runFont = CodeFont(font);
			[result addAttribute:NSBackgroundColorAttributeName value:NSColor.quaternarySystemFillColor range:range];
		}
		else
		{
			NSFontDescriptorSymbolicTraits traits = 0;
			if(intent & NSInlinePresentationIntentStronglyEmphasized)
				traits |= NSFontDescriptorTraitBold;
			if(intent & NSInlinePresentationIntentEmphasized)
				traits |= NSFontDescriptorTraitItalic;
			if(traits)
				runFont = FontWithTraits(font, traits);
		}
		[result addAttribute:NSFontAttributeName value:runFont range:range];
		if(intent & NSInlinePresentationIntentStrikethrough)
			[result addAttribute:NSStrikethroughStyleAttributeName value:@(NSUnderlineStyleSingle) range:range];
		if(id link = attributes[NSLinkAttributeName])
			[result addAttribute:NSLinkAttributeName value:link range:range];
	}];
	return result;
}

static NSParagraphStyle* IndentedStyle (CGFloat firstLine, CGFloat rest)
{
	NSMutableParagraphStyle* style = [NSMutableParagraphStyle new];
	style.firstLineHeadIndent = firstLine;
	style.headIndent          = rest;
	style.tabStops            = @[ [[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:rest options:@{ }] ];
	return style;
}

NSAttributedString* AgentMarkdownAttributedString (NSString* markdown, NSFont* font)
{
	static NSRegularExpression* const fence      = Regex(@"^\\s*(```|~~~)");
	static NSRegularExpression* const heading    = Regex(@"^(#{1,6})\\s+(.*?)\\s*#*\\s*$");
	static NSRegularExpression* const bullet     = Regex(@"^(\\s*)[-*+]\\s+(.*)$");
	static NSRegularExpression* const ordered    = Regex(@"^(\\s*)(\\d+[.)])\\s+(.*)$");
	static NSRegularExpression* const quote      = Regex(@"^\\s*>\\s?(.*)$");
	static NSRegularExpression* const rule       = Regex(@"^\\s*([-*_])(\\s*\\1){2,}\\s*$");
	static NSRegularExpression* const tableRow   = Regex(@"^\\s*\\|");

	NSColor* text      = NSColor.textColor;
	NSColor* secondary = NSColor.secondaryLabelColor;
	NSFont* codeFont   = CodeFont(font);

	NSTextBlock* codeBlock = nil; // one per fence, so its lines share a background
	NSMutableAttributedString* result = [NSMutableAttributedString new];
	NSArray<NSString*>* lines = [markdown componentsSeparatedByString:@"\n"];
	for(NSUInteger i = 0; i < lines.count; ++i)
	{
		NSString* line = lines[i];
		NSString* newline = i + 1 < lines.count ? @"\n" : @"";
		NSAttributedString* rendered = nil;
		NSParagraphStyle* style = nil;

		if(Match(fence, line))
		{
			if(codeBlock)
			{
				codeBlock = nil;
				rendered = [[NSAttributedString alloc] initWithString:@"" attributes:@{ NSFontAttributeName: font }];
			}
			else
			{
				codeBlock = [NSTextBlock new];
				codeBlock.backgroundColor = NSColor.quaternarySystemFillColor;
				[codeBlock setValue:100 type:NSTextBlockPercentageValueType forDimension:NSTextBlockWidth]; // a block without a width is as narrow as a letter
				[codeBlock setWidth:6 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockPadding];
				[codeBlock setWidth:4 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockMargin edge:NSMinYEdge];
				[codeBlock setWidth:4 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockMargin edge:NSMaxYEdge];
				NSString* language = [[line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] substringFromIndex:3];
				rendered = [[NSAttributedString alloc] initWithString:language attributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:font.pointSize - 2], NSForegroundColorAttributeName: secondary }];
				NSMutableParagraphStyle* blockStyle = [NSMutableParagraphStyle new];
				blockStyle.textBlocks = @[ codeBlock ];
				style = blockStyle;
			}
		}
		else if(codeBlock)
		{
			rendered = [[NSAttributedString alloc] initWithString:line attributes:@{ NSFontAttributeName: codeFont, NSForegroundColorAttributeName: text }];
			NSMutableParagraphStyle* blockStyle = [NSMutableParagraphStyle new];
			blockStyle.textBlocks = @[ codeBlock ];
			style = blockStyle;
		}
		else if(NSTextCheckingResult* m = Match(heading, line))
		{
			NSUInteger level = [m rangeAtIndex:1].length;
			CGFloat extra = level == 1 ? 5 : (level == 2 ? 3 : (level == 3 ? 1 : 0));
			NSFont* headingFont = [NSFont systemFontOfSize:font.pointSize + extra weight:NSFontWeightSemibold];
			rendered = InlineMarkdown(Group(m, 2, line), headingFont, text);
			NSMutableParagraphStyle* headingStyle = [NSMutableParagraphStyle new];
			headingStyle.paragraphSpacingBefore = 6;
			style = headingStyle;
		}
		else if(Match(rule, line))
		{
			rendered = [[NSAttributedString alloc] initWithString:@"———" attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: secondary }];
		}
		else if(NSTextCheckingResult* m = Match(bullet, line))
		{
			CGFloat indent = 14 * (Group(m, 1, line).length / 2);
			NSMutableAttributedString* item = [[NSMutableAttributedString alloc] initWithString:@"•\t" attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: secondary }];
			[item appendAttributedString:InlineMarkdown(Group(m, 2, line), font, text)];
			rendered = item;
			style = IndentedStyle(indent, indent + 14);
		}
		else if(NSTextCheckingResult* m = Match(ordered, line))
		{
			CGFloat indent = 14 * (Group(m, 1, line).length / 2);
			NSMutableAttributedString* item = [[NSMutableAttributedString alloc] initWithString:[Group(m, 2, line) stringByAppendingString:@"\t"] attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: secondary }];
			[item appendAttributedString:InlineMarkdown(Group(m, 3, line), font, text)];
			rendered = item;
			style = IndentedStyle(indent, indent + 22);
		}
		else if(NSTextCheckingResult* m = Match(quote, line))
		{
			rendered = InlineMarkdown(Group(m, 1, line), font, secondary);
			style = IndentedStyle(12, 12);
		}
		else if(Match(tableRow, line))
		{
			rendered = [[NSAttributedString alloc] initWithString:line attributes:@{ NSFontAttributeName: codeFont, NSForegroundColorAttributeName: text }];
		}
		else
		{
			rendered = InlineMarkdown(line, font, text);
		}

		NSMutableAttributedString* paragraph = [rendered mutableCopy];
		[paragraph appendAttributedString:[[NSAttributedString alloc] initWithString:newline attributes:@{ NSFontAttributeName: font }]];
		if(style)
			[paragraph addAttribute:NSParagraphStyleAttributeName value:style range:NSMakeRange(0, paragraph.length)];
		[result appendAttributedString:paragraph];
	}
	return result;
}
