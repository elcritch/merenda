## Kosmo aliases for NimKit's reusable search controls.

import merenda/nimkit/controls
export
  SearchBar, SearchQueryAction, SearchAction, SearchBarWidth, SearchBarHeight,
  SearchBarInset, newSearchBar, queryField, query, `query=`, `hasMatches=`,
  `errorMessage=`, errorMessage, regularExpression, `regularExpression=`,
  enableExpressions, caseSensitive, `caseSensitive=`, enableCaseSensitivity,
  replacementVisible, `replacementVisible=`, enableReplacement, replacementField, close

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
