#import "AcpPermissionSupport.h"
#import "AnthropicSupport.h"

NSDictionary* AcpPermissionDiff (NSDictionary* toolCall)
{
	if(![toolCall[@"kind"] isEqual:@"edit"] || ![toolCall[@"content"] isKindOfClass:[NSArray class]]) return nil;
	NSMutableArray* diffs = [NSMutableArray array];
	for(NSDictionary* block in toolCall[@"content"])
		if([block isKindOfClass:[NSDictionary class]] && [block[@"type"] isEqual:@"diff"])
			[diffs addObject:block];
	// A single review maps to one file. Multi-file proposals use the legacy permission alert.
	return diffs.count == 1 ? diffs.firstObject : nil;
}

NSString* AcpPermissionProposedContents (NSString* original, NSDictionary* diff, NSString** errorMessage)
{
	id oldText = diff[@"oldText"], newText = diff[@"newText"];
	if(![newText isKindOfClass:[NSString class]]) { if(errorMessage) *errorMessage = @"The ACP diff has no replacement text."; return nil; }
	if(![oldText isKindOfClass:[NSString class]] || ![oldText length]) return newText;
	return AnthropicApplyEdit(original, oldText, newText, NO, errorMessage);
}

NSString* AcpPermissionOptionForOutcome (NSArray<NSDictionary*>* options, BOOL accepted)
{
	NSString* preferred = accepted ? @"allow_once" : @"reject_once";
	NSString* fallback = accepted ? @"allow_always" : @"reject_always";
	for(NSDictionary* option in options) if([option[@"kind"] isEqual:preferred]) return option[@"optionId"];
	for(NSDictionary* option in options) if([option[@"kind"] isEqual:fallback]) return option[@"optionId"];
	return nil;
}
