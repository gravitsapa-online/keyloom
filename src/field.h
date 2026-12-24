// Field policy is independent of the app name, except where selection has
// different semantics (Terminal scrollback and asynchronous Chromium views).
typedef NS_ENUM(NSUInteger, EditMethod) {
    EditSkip, EditRange, EditSelectedText, EditUnicode, EditTerminal
};
typedef NS_ENUM(NSUInteger, ReadMethod) {
    ReadNone, ReadRange, ReadAttributedRange, ReadShortValue
};
typedef struct {
    ReadMethod read;
    EditMethod edit;
} FieldPlan;

static BOOL textField(NSString *role, NSString *subrole, BOOL editable) {
    return editable || [subrole isEqual:@"AXSearchField"] ||
        [@[@"AXTextField", @"AXTextArea", @"AXComboBox", @"AXSearchField"] containsObject:role];
}

static FieldPlan fieldPlan(NSArray *parameters, BOOL shortValue, BOOL terminal, BOOL chromium,
                           BOOL canSelect, BOOL canWriteSelection) {
    FieldPlan plan = {ReadNone, EditSkip};
    if ([parameters containsObject:@"AXStringForRange"]) plan.read = ReadRange;
    else if ([parameters containsObject:@"AXAttributedStringForRange"]) plan.read = ReadAttributedRange;
    else if (shortValue) plan.read = ReadShortValue;
    else return plan;

    if (terminal) plan.edit = EditTerminal;
    else if ([parameters containsObject:@"AXReplaceRangeWithText"]) plan.edit = EditRange;
    else if (!chromium && canSelect)
        plan.edit = canWriteSelection ? EditSelectedText : EditUnicode;
    return plan;
}
