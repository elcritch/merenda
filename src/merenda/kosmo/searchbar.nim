## Kosmo aliases for NimKit's reusable search controls.

when defined(merendaNimkitDynlib):
  from ../nimkit import
    SearchBar, SearchBarWidth, SearchBarHeight, SearchBarInset, SearchQueryAction,
    SearchAction, newSearchBar, query, `query=`, queryField, replacementField,
    replacementVisible, `replacementVisible=`, regularExpression, `regularExpression=`,
    errorMessage, `errorMessage=`, caseSensitive, close, enableCaseSensitivity,
    enableExpressions, enableReplacement, `hasMatches=`
  export
    SearchBar, SearchBarWidth, SearchBarHeight, SearchBarInset, SearchQueryAction,
    SearchAction, newSearchBar, query, `query=`, queryField, replacementField,
    replacementVisible, `replacementVisible=`, regularExpression, `regularExpression=`,
    errorMessage, `errorMessage=`, caseSensitive, close, enableCaseSensitivity,
    enableExpressions, enableReplacement, `hasMatches=`
else:
  import ../nimkit/controls/searchbars
  export searchbars

type
  KosmoSearchBar* = SearchBar
  KosmoSearchQueryAction* = SearchQueryAction
  KosmoSearchAction* = SearchAction

const
  KosmoSearchBarWidth* = SearchBarWidth
  KosmoSearchBarHeight* = SearchBarHeight
  KosmoSearchBarInset* = SearchBarInset

proc newKosmoSearchBar*(
    accessibilitySubject: string,
    onQueryChanged: SearchQueryAction,
    onPrevious, onNext, onClose: SearchAction,
): SearchBar =
  newSearchBar(accessibilitySubject, onQueryChanged, onPrevious, onNext, onClose)
