## Case-insensitive fuzzy subsequence scoring shared by Merenda's pickers.

import std/strutils

const DefaultFuzzyWordBoundaries* = {'/', '\\', '_', '-', '.'}

func fuzzyMatchScore*(
    candidate, query: string, wordBoundaries = DefaultFuzzyWordBoundaries
): int =
  ## Score `query` as a case-insensitive subsequence of `candidate`.
  ##
  ## Returns `low(int)` when `query` does not match. Matches at the start or
  ## after a character in `wordBoundaries`, consecutive matches, earlier
  ## matches and shorter candidates score higher. An empty query scores zero.
  let
    normalizedCandidate = candidate.toLowerAscii()
    normalizedQuery = query.strip().toLowerAscii()
  if normalizedQuery.len == 0:
    return 0

  var
    candidateIndex = 0
    firstMatch = -1
    previousMatch = -2
  for queryCharacter in normalizedQuery:
    var matchIndex = -1
    while candidateIndex < normalizedCandidate.len:
      if normalizedCandidate[candidateIndex] == queryCharacter:
        matchIndex = candidateIndex
        inc candidateIndex
        break
      inc candidateIndex
    if matchIndex < 0:
      return low(int)
    if firstMatch < 0:
      firstMatch = matchIndex
    result += 10
    if matchIndex == 0 or normalizedCandidate[matchIndex - 1] in wordBoundaries:
      result += 18
    if matchIndex == previousMatch + 1:
      result += 12
    previousMatch = matchIndex

  result -= firstMatch * 2
  result -= normalizedCandidate.len div 4
