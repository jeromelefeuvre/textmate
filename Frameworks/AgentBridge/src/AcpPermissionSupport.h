// Pure helpers for reconstructing file contents from ACP edit permission diffs.
NSArray<NSDictionary*>* AcpPermissionDiffs (NSDictionary* toolCall);
NSDictionary* AcpPermissionDiff (NSDictionary* toolCall);
NSString* AcpPermissionProposedContents (NSString* original, NSDictionary* diff, NSString** errorMessage);
NSString* AcpPermissionOptionForOutcome (NSArray<NSDictionary*>* options, BOOL accepted);
