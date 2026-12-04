//
//  ApplePrivate.m
//  Pock
//

#import "ApplePrivate.h"

NSArray<NSView *> *PockTopLevelFunctionRowViews(void) {
	@try {
		NSArray *views = [NSFunctionRow _topLevelFunctionRowViews];
		NSMutableArray<NSView *> *result = [NSMutableArray arrayWithCapacity:views.count];
		for (id obj in views) {
			if ([obj isKindOfClass:[NSView class]]) {
				[result addObject:obj];
			}
		}
		return result;
	} @catch (NSException *exception) {
		return @[];
	}
}
