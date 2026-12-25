const DEFAULT_PLAYER_ROUNDS = 1;
function buildSinglesSchedule(activity, sourcePlayers, courtCount = 1, courtLabels = []) {
  if (!sourcePlayers || sourcePlayers.length < 2) throw new Error('单打轮转至少需要 2 人');
  const players = shuffle(sourcePlayers);
  const rounds = activity.rotationBatchCount || 4;
  const targetMatches = Math.min(Math.ceil(players.length * rounds / 2), 100);
  const offsets = [];
  if (players.length % 2 === 0 && rounds % 2 === 1) offsets.push(players.length / 2);
  for (let offset = 1; offset <= Math.floor(players.length / 2); offset += 1) {
    if (!offsets.includes(offset)) offsets.push(offset);
  }
  if (players.length % 2 === 1) {
    const remainingRounds = rounds % (players.length - 1);
    if (remainingRounds % 2 === 1) {
      offsets.splice(offsets.indexOf(1), 1);
      offsets.splice(Math.floor(remainingRounds / 2), 0, 1);
    }
  }
  const pairCycle = offsets.flatMap((offset) => {
    const pairs = [];
    const limit = offset === players.length / 2 ? players.length / 2 : players.length;
    for (let index = 0; index < limit; index += 1) {
      pairs.push([players[index], players[(index + offset) % players.length]]);
    }
    return orderSinglesPairs(pairs);
  });
  const matches = [];
  let batchRound = 1;
  let usedIds = new Set();
  let courtNos = buildShuffledCourtNos(courtCount);
  for (let index = 0; index < targetMatches; index += 1) {
    const [left, right] = pairCycle[index % pairCycle.length];
    if (courtNos.length === 0 || usedIds.has(left._id) || usedIds.has(right._id)) {
      batchRound += 1;
      usedIds = new Set();
      courtNos = buildShuffledCourtNos(courtCount);
    }
    const courtNo = courtNos.shift();
    usedIds.add(left._id);
    usedIds.add(right._id);
    matches.push({
      activityId: activity._id,
      mode: activity.mode,
      group: 'none',
      round: matches.length + 1,
      batchRound,
      courtNo,
      courtLabel: getCourtLabel(courtLabels, courtNo),
      team1: buildPlayerTeam([left]),
      team2: buildPlayerTeam([right]),
      waitingPlayers: players.filter((item) => item._id !== left._id && item._id !== right._id).map(simplePlayer)
    });
  }
  return matches;
}

function orderSinglesPairs(pairs) {
  const remaining = pairs.slice();
  const result = [];
  const appearances = {};
  let usedIds = new Set();
  while (remaining.length) {
    let bestIndex = -1;
    let bestScore = null;
    remaining.forEach(([left, right], index) => {
      if (usedIds.has(left._id) || usedIds.has(right._id)) return;
      const leftCount = appearances[left._id] || 0;
      const rightCount = appearances[right._id] || 0;
      const score = [Math.max(leftCount, rightCount), leftCount + rightCount];
      if (!bestScore || score[0] < bestScore[0] || (score[0] === bestScore[0] && score[1] < bestScore[1])) {
        bestIndex = index;
        bestScore = score;
      }
    });
    if (bestIndex < 0) {
      usedIds = new Set();
      continue;
    }
    const [left, right] = remaining[bestIndex];
    appearances[left._id] = (appearances[left._id] || 0) + 1;
    appearances[right._id] = (appearances[right._id] || 0) + 1;
    usedIds.add(left._id);
    usedIds.add(right._id);
    result.push(...remaining.splice(bestIndex, 1));
  }
  return result;
}

function buildRotationSchedule(activity, sourcePlayers, group, courtCount = 1, courtLabels = []) {
  const attemptCount = sourcePlayers.length === 7 ? 18 : 1;
  let bestMatches = [];
  let bestScore = null;
  for (let attempt = 0; attempt < attemptCount; attempt += 1) {
    const matches = buildRotationScheduleAttempt(activity, sourcePlayers, group, courtCount, courtLabels);
    const score = scoreRotationSchedule(matches, sourcePlayers, shouldAvoidMaleVsFemale(activity));
    if (!bestScore || compareRotationScheduleScore(score, bestScore) < 0) {
      bestMatches = matches;
      bestScore = score;
    }
    if (score.playSpread === 0 && score.maxStreak <= 2 && score.maxPartnerCount <= 2 && score.badGenderCount === 0) break;
  }
  return bestMatches;
}

function buildRotationScheduleAttempt(activity, sourcePlayers, group, courtCount = 1, courtLabels = []) {
  const players = sourcePlayers.map((item) => ({
    ...item,
    tmpPlayCount: 0,
    tmpLastMatchIndex: -2,
    tmpConsecutiveCount: 0
  }));
  const totalMatches = getRotationMatchCount(players.length, courtCount, activity.rotationBatchCount);
  const matches = [];
  const partnerCounts = {};
  const opponentCounts = {};
  let batchRound = 1;
  const ruleOptions = getMatchRuleOptions(activity);

  while (matches.length < totalMatches) {
    let generatedInBatch = 0;
    const usedIds = new Set();
    const courtNos = buildShuffledCourtNos(courtCount);
    for (let courtIndex = 0; courtIndex < courtNos.length && matches.length < totalMatches; courtIndex += 1) {
      const courtNo = courtNos[courtIndex];
      const availablePlayers = players.filter((item) => !usedIds.has(item._id));
      if (availablePlayers.length < 4) break;
      const matchIndex = matches.length;
      const selected = selectRotationPlayers(availablePlayers, partnerCounts, opponentCounts, ruleOptions, matchIndex, players);
      selected.forEach((item) => {
        item.tmpPlayCount = (item.tmpPlayCount || 0) + 1;
        item.tmpConsecutiveCount = item.tmpLastMatchIndex === matchIndex - 1
          ? (item.tmpConsecutiveCount || 0) + 1
          : 1;
        item.tmpLastMatchIndex = matchIndex;
        usedIds.add(item._id);
      });
      const paired = pairPlayers(selected, partnerCounts, opponentCounts, ruleOptions);
      addPartnerCount(partnerCounts, paired.team1);
      addPartnerCount(partnerCounts, paired.team2);
      addOpponentCount(opponentCounts, paired.team1, paired.team2);
      const selectedIds = selected.map((item) => item._id);
      matches.push({
        activityId: activity._id,
        mode: activity.mode,
        group,
        round: matches.length + 1,
        batchRound,
        courtNo,
        courtLabel: getCourtLabel(courtLabels, courtNo),
        team1: buildPlayerTeam(paired.team1),
        team2: buildPlayerTeam(paired.team2),
        waitingPlayers: players.filter((item) => !selectedIds.includes(item._id)).map(simplePlayer)
      });
      generatedInBatch += 1;
    }
    if (!generatedInBatch) break;
    batchRound += 1;
  }

  return matches;
}

function scoreRotationSchedule(matches, sourcePlayers, enforceGenderRule = false) {
  const appearances = Object.fromEntries(sourcePlayers.map((item) => [item._id, 0]));
  const streaks = Object.fromEntries(sourcePlayers.map((item) => [item._id, 0]));
  const partnerCounts = {};
  let maxStreak = 0;
  let badGenderCount = 0;
  matches.forEach((match) => {
    const playingIds = new Set((match.team1.playerIds || []).concat(match.team2.playerIds || []));
    sourcePlayers.forEach((player) => {
      if (playingIds.has(player._id)) {
        appearances[player._id] += 1;
        streaks[player._id] += 1;
        maxStreak = Math.max(maxStreak, streaks[player._id]);
      } else {
        streaks[player._id] = 0;
      }
    });
    [match.team1.playerIds || [], match.team2.playerIds || []].forEach((ids) => {
      const key = ids.slice().sort().join('__');
      partnerCounts[key] = (partnerCounts[key] || 0) + 1;
    });
    if (enforceGenderRule && isMaleVsFemale(teamGenderType(match.team1.players || []), teamGenderType(match.team2.players || []))) {
      badGenderCount += 1;
    }
  });
  const playCounts = Object.values(appearances);
  return {
    playSpread: playCounts.length ? Math.max(...playCounts) - Math.min(...playCounts) : 0,
    maxStreak,
    maxPartnerCount: Math.max(0, ...Object.values(partnerCounts)),
    repeatedPartnerTotal: Object.values(partnerCounts).reduce((sum, count) => sum + Math.max(count - 1, 0), 0),
    badGenderCount
  };
}

function compareRotationScheduleScore(a, b) {
  return (a.badGenderCount - b.badGenderCount)
    || (a.playSpread - b.playSpread)
    || (a.maxStreak - b.maxStreak)
    || (a.maxPartnerCount - b.maxPartnerCount)
    || (a.repeatedPartnerTotal - b.repeatedPartnerTotal);
}

function getRotationMatchCount(playerCount, courtCount, roundCount) {
  const requestedRoundCount = Number(roundCount);
  const targetRounds = Number.isInteger(requestedRoundCount) && requestedRoundCount > 0
    ? requestedRoundCount
    : DEFAULT_PLAYER_ROUNDS;
  return Math.min(Math.max(playerCount * targetRounds, 1), 100);
}

function getFixedTeamMatchCount(pairingCount, teamCount, roundCount) {
  const requestedRoundCount = Number(roundCount);
  if (Number.isInteger(requestedRoundCount) && requestedRoundCount > 0) {
    return Math.min(pairingCount, Math.max(Math.ceil((teamCount * requestedRoundCount) / 2), 1), 100);
  }
  return Math.min(pairingCount, 100);
}

function buildFixedTeamSchedule(activity, teams, courtCount = 1, courtLabels = []) {
  const pool = teams.map((item) => ({ ...item, tmpPlayCount: 0 }));
  const pairings = buildFixedTeamPairingsByType(pool, activity.fixedTeamScheduleType, shouldAvoidMaleVsFemale(activity));
  const maxMatches = getFixedTeamMatchCount(pairings.length, pool.length, activity.rotationBatchCount);
  const matches = [];
  let batchRound = 1;

  while (pairings.length && matches.length < maxMatches) {
    const batch = [];
    const batchUsedIds = new Set();
    const courtNos = buildShuffledCourtNos(courtCount);
    for (let courtIndex = 0; courtIndex < courtNos.length && pairings.length && matches.length + batch.length < maxMatches; courtIndex += 1) {
      const courtNo = courtNos[courtIndex];
      const pairingIndex = selectFixedPairingIndex(pairings, batchUsedIds);
      if (pairingIndex < 0) break;
      const pairing = pairings.splice(pairingIndex, 1)[0];
      pairing.teams.forEach((team) => {
        team.tmpPlayCount = (team.tmpPlayCount || 0) + 1;
        batchUsedIds.add(team._id);
      });
      batch.push({ courtNo, teams: pairing.teams, stage: pairing.stage });
    }

    if (!batch.length && matches.length < maxMatches) {
      const pairing = pairings.shift();
      pairing.teams.forEach((team) => { team.tmpPlayCount = (team.tmpPlayCount || 0) + 1; });
      batch.push({ courtNo: courtNos[0], teams: pairing.teams, stage: pairing.stage });
      pairing.teams.forEach((team) => batchUsedIds.add(team._id));
    }

    const waitingTeams = pool
      .filter((item) => !batchUsedIds.has(item._id))
      .map((item) => ({ _id: item._id, name: item.name }));

    batch.forEach((item) => {
      if (matches.length >= maxMatches) return;
      matches.push({
        activityId: activity._id,
        mode: activity.mode,
        group: 'none',
        stage: item.stage || 'round_robin',
        round: matches.length + 1,
        batchRound,
        courtNo: item.courtNo,
        courtLabel: getCourtLabel(courtLabels, item.courtNo),
        team1: buildFixedTeam(item.teams[0]),
        team2: buildFixedTeam(item.teams[1]),
        waitingPlayers: waitingTeams
      });
    });

    batchRound += 1;
  }
  return matches;
}

function buildMixedMatchSchedule(activity, sourcePlayers, courtCount = 1, courtLabels = []) {
  const players = sourcePlayers.map((item) => ({ ...item, tmpPlayCount: 0 }));
  const partnerPairs = buildMixedPartnerPairs(players);
  const totalMatches = getRotationMatchCount(players.length, courtCount, activity.rotationBatchCount);
  return buildPartnerCoverageSchedule(activity, players, partnerPairs, 'none', courtCount, courtLabels, totalMatches);
}

function buildPartnerCoverageSchedule(activity, players, partnerPairs, group, courtCount = 1, courtLabels = [], maxMatches = 100) {
  const remainingPairs = shuffle(partnerPairs);
  const allPairs = partnerPairs.slice();
  const playCounts = {};
  const matches = [];
  let batchRound = 1;

  while (remainingPairs.length && matches.length < maxMatches) {
    let generatedInBatch = 0;
    const batchUsedIds = new Set();
    const courtNos = buildShuffledCourtNos(courtCount);
    for (let courtIndex = 0; courtIndex < courtNos.length && remainingPairs.length && matches.length < maxMatches; courtIndex += 1) {
      const courtNo = courtNos[courtIndex];
      const selectedPairIndexes = selectPartnerPairIndexes(remainingPairs, batchUsedIds, playCounts, shouldAvoidMaleVsFemale(activity));
      let pair1;
      let pair2;

      if (selectedPairIndexes) {
        pair1 = remainingPairs[selectedPairIndexes[0]];
        pair2 = remainingPairs[selectedPairIndexes[1]];
        removePairIndexes(remainingPairs, selectedPairIndexes);
      } else {
        if (batchUsedIds.size) break;
        pair1 = takeFirstPairAvailableForBatch(remainingPairs, batchUsedIds);
        if (!pair1) break;
        pair2 = findFillerPair(pair1, allPairs, batchUsedIds, shouldAvoidMaleVsFemale(activity));
        if (!pair2) {
          throw new Error('当前人员组合无法完整覆盖所有搭档，请调整人数或分组');
        }
      }

      const selectedIds = pair1.playerIds.concat(pair2.playerIds);
      selectedIds.forEach((playerId) => {
        playCounts[playerId] = (playCounts[playerId] || 0) + 1;
        batchUsedIds.add(playerId);
      });

      matches.push({
        activityId: activity._id,
        mode: activity.mode,
        group,
        round: matches.length + 1,
        batchRound,
        courtNo,
        courtLabel: getCourtLabel(courtLabels, courtNo),
        team1: buildPlayerTeam(pair1.players),
        team2: buildPlayerTeam(pair2.players),
        waitingPlayers: players.filter((item) => !selectedIds.includes(item._id)).map(simplePlayer)
      });
      generatedInBatch += 1;
    }
    if (!generatedInBatch) break;
    batchRound += 1;
  }

  return matches;
}

function buildAllPartnerPairs(players) {
  const pairs = [];
  for (let i = 0; i < players.length; i += 1) {
    for (let j = i + 1; j < players.length; j += 1) {
      pairs.push(buildPartnerPair(players[i], players[j]));
    }
  }
  return pairs;
}

function buildMixedPartnerPairs(players) {
  const males = players.filter((item) => genderOf(item) === 'male');
  const females = players.filter((item) => genderOf(item) === 'female');
  const pairs = [];
  males.forEach((male) => {
    females.forEach((female) => {
      pairs.push(buildPartnerPair(male, female));
    });
  });
  return pairs;
}

function buildPartnerPair(player1, player2) {
  const players = [player1, player2];
  const playerIds = players.map((item) => item._id);
  return {
    key: playerIds.slice().sort().join('__'),
    players,
    playerIds,
    type: teamGenderType(players)
  };
}

function selectPartnerPairIndexes(pairs, batchUsedIds, playCounts, avoidMaleVsFemale = true) {
  let best = null;
  for (let i = 0; i < pairs.length; i += 1) {
    const pair1 = pairs[i];
    if (pairTouchesUsed(pair1, batchUsedIds)) continue;
    for (let j = i + 1; j < pairs.length; j += 1) {
      const pair2 = pairs[j];
      if (!canPairsPlay(pair1, pair2, batchUsedIds, avoidMaleVsFemale)) continue;
      const candidate = buildPairMatchCandidate(pair1, pair2, playCounts, i, j);
      if (!best || comparePairMatchCandidate(candidate, best) < 0) {
        best = candidate;
      }
    }
  }
  return best ? [best.index1, best.index2] : null;
}

function buildPairMatchCandidate(pair1, pair2, playCounts, index1, index2) {
  const ids = pair1.playerIds.concat(pair2.playerIds);
  const counts = ids.map((playerId) => playCounts[playerId] || 0);
  const max = Math.max(...counts);
  const min = Math.min(...counts);
  const total = counts.reduce((sum, count) => sum + count, 0);
  return {
    index1,
    index2,
    max,
    total,
    spread: max - min,
    random: Math.random()
  };
}

function comparePairMatchCandidate(a, b) {
  return (a.max - b.max)
    || (a.total - b.total)
    || (a.spread - b.spread)
    || (a.random - b.random);
}

function canPairsPlay(pair1, pair2, batchUsedIds, avoidMaleVsFemale = true) {
  if (pairTouchesUsed(pair1, batchUsedIds) || pairTouchesUsed(pair2, batchUsedIds)) return false;
  if (pairsSharePlayer(pair1, pair2)) return false;
  return !avoidMaleVsFemale || !isMaleVsFemale(pair1.type, pair2.type);
}

function pairTouchesUsed(pair, usedIds) {
  return pair.playerIds.some((playerId) => usedIds.has(playerId));
}

function pairsSharePlayer(pair1, pair2) {
  return pair1.playerIds.some((playerId) => pair2.playerIds.includes(playerId));
}

function removePairIndexes(pairs, indexes) {
  indexes.slice().sort((a, b) => b - a).forEach((index) => {
    pairs.splice(index, 1);
  });
}

function takeFirstPairAvailableForBatch(pairs, batchUsedIds) {
  const index = pairs.findIndex((pair) => !pairTouchesUsed(pair, batchUsedIds));
  if (index < 0) return null;
  return pairs.splice(index, 1)[0];
}

function findFillerPair(pair, allPairs, batchUsedIds, avoidMaleVsFemale = true) {
  const candidates = allPairs.filter((candidate) => canPairsPlay(pair, candidate, batchUsedIds, avoidMaleVsFemale));
  return shuffle(candidates)[0] || null;
}

function buildFixedTeamPairingsByType(teams, scheduleType = 'single', avoidMaleVsFemale = true) {
  const type = normalizeFixedTeamScheduleType(scheduleType);
  if (type === 'double') {
    const first = buildFixedTeamPairings(teams, avoidMaleVsFemale, 'round_robin');
    const second = buildFixedTeamPairings(teams, avoidMaleVsFemale, 'round_robin_2');
    return first.concat(second);
  }
  if (type === 'group_knockout') {
    return buildGroupKnockoutPairings(teams, avoidMaleVsFemale);
  }
  return buildFixedTeamPairings(teams, avoidMaleVsFemale, 'round_robin');
}

function buildFixedTeamPairings(teams, avoidMaleVsFemale = true, stage = 'round_robin') {
  const pairings = [];
  for (let i = 0; i < teams.length; i += 1) {
    for (let j = i + 1; j < teams.length; j += 1) {
      const team1Type = fixedTeamGenderType(teams[i]);
      const team2Type = fixedTeamGenderType(teams[j]);
      if (avoidMaleVsFemale && isMaleVsFemale(team1Type, team2Type)) continue;
      const sameType = team1Type === team2Type || (team1Type === 'mixed' && team2Type === 'mixed');
      pairings.push({
        teams: [teams[i], teams[j]],
        stage,
        priority: sameType ? 0 : 2,
        random: Math.random()
      });
    }
  }
  if (!pairings.length) {
    throw new Error('当前固定队伍只有男双和女双，无法公平生成对阵');
  }
  return pairings;
}

function buildGroupKnockoutPairings(teams, avoidMaleVsFemale = true) {
  const seededTeams = teams.slice().sort((a, b) => String(a.name || '').localeCompare(String(b.name || ''), 'zh-Hans-CN'));
  const groups = [[], []];
  seededTeams.forEach((team, index) => {
    groups[index % 2].push(team);
  });
  const groupPairings = groups.flatMap((groupTeams, groupIndex) => {
    const stage = groupIndex === 0 ? 'group_A' : 'group_B';
    return groupTeams.length >= 2 ? buildFixedTeamPairings(groupTeams, avoidMaleVsFemale, stage) : [];
  });
  const knockoutPairings = buildKnockoutPlaceholderPairings(groups, avoidMaleVsFemale);
  const pairings = groupPairings.concat(knockoutPairings);
  if (!pairings.length) {
    throw new Error('当前固定队伍不足以生成小组赛');
  }
  return pairings;
}

function buildKnockoutPlaceholderPairings(groups, avoidMaleVsFemale = true) {
  const groupA = groups[0] || [];
  const groupB = groups[1] || [];
  if (groupA.length < 2 || groupB.length < 2) return [];
  return [
    buildFixedPairing(groupA[0], groupB[1], avoidMaleVsFemale, 'semifinal', 1),
    buildFixedPairing(groupB[0], groupA[1], avoidMaleVsFemale, 'semifinal', 1),
    buildFixedPairing(groupA[0], groupB[0], avoidMaleVsFemale, 'final', 3)
  ].filter(Boolean);
}

function buildFixedPairing(team1, team2, avoidMaleVsFemale, stage, priorityOffset = 0) {
  if (!team1 || !team2) return null;
  const team1Type = fixedTeamGenderType(team1);
  const team2Type = fixedTeamGenderType(team2);
  if (avoidMaleVsFemale && isMaleVsFemale(team1Type, team2Type)) return null;
  const sameType = team1Type === team2Type || (team1Type === 'mixed' && team2Type === 'mixed');
  return {
    teams: [team1, team2],
    stage,
    priority: (sameType ? 0 : 2) + priorityOffset,
    random: Math.random()
  };
}

function selectFixedPairingIndex(pairings, batchUsedIds) {
  let bestIndex = -1;
  let bestCandidate = null;
  pairings.forEach((pairing, index) => {
    if (pairing.teams.some((team) => batchUsedIds && batchUsedIds.has(team._id))) return;
    const candidate = buildCandidate(pairing.teams, pairing.priority);
    candidate.random = pairing.random;
    if (!bestCandidate || compareFixedPairing(candidate, bestCandidate) < 0) {
      bestCandidate = candidate;
      bestIndex = index;
    }
  });
  return bestIndex;
}

function compareFixedPairing(a, b) {
  return (a.max - b.max)
    || (a.total - b.total)
    || (a.priority - b.priority)
    || (a.spread - b.spread)
    || (a.random - b.random);
}

function selectRotationPlayers(players, partnerCounts = {}, opponentCounts = {}, ruleOptions = {}, matchIndex = 0, allPlayers = players) {
  const poolSize = players.length > 12 ? 10 : players.length;
  const candidatePool = takeLeast(players, poolSize);
  const candidates = buildRotationPlayerCandidates(candidatePool, partnerCounts, opponentCounts, ruleOptions, matchIndex, allPlayers);

  if (!candidates.length && candidatePool.length >= 4) {
    const fallback = takeLeast(candidatePool, 4);
    const pairing = findBestPairing(fallback, partnerCounts, opponentCounts, ruleOptions);
    candidates.push(buildRotationCandidate(fallback, pairing, 99, matchIndex, allPlayers));
  }

  candidates.sort(compareRotationCandidate);
  return candidates[0].items;
}

function selectMixedMatchPlayers(players) {
  const malePlayers = players.filter((item) => genderOf(item) === 'male');
  const femalePlayers = players.filter((item) => genderOf(item) === 'female');
  const selected = takeLeast(malePlayers, 2).concat(takeLeast(femalePlayers, 2));
  return selected.length === 4 ? selected : [];
}

function pairMixedPlayers(players) {
  const males = players.filter((item) => genderOf(item) === 'male');
  const females = players.filter((item) => genderOf(item) === 'female');
  return {
    team1: [males[0], females[0]],
    team2: [males[1], females[1]]
  };
}

function addRotationCandidate(candidates, items, priority) {
  if (items.length !== 4) return;
  const uniqueIds = new Set(items.map((item) => item._id));
  if (uniqueIds.size !== 4) return;
  candidates.push(buildCandidate(items, priority));
}

function buildCandidate(items, priority) {
  const counts = items.map((item) => item.tmpPlayCount || 0);
  const total = counts.reduce((sum, count) => sum + count, 0);
  const max = Math.max(...counts);
  const min = Math.min(...counts);
  return {
    items,
    priority,
    total,
    max,
    spread: max - min
  };
}

function compareCandidate(a, b) {
  return (a.max - b.max)
    || (a.total - b.total)
    || (a.priority - b.priority)
    || (a.spread - b.spread)
    || (Math.random() - 0.5);
}

function buildRotationPlayerCandidates(players, partnerCounts, opponentCounts, ruleOptions = {}, matchIndex = 0, allPlayers = players) {
  const candidates = [];
  for (let a = 0; a < players.length - 3; a += 1) {
    for (let b = a + 1; b < players.length - 2; b += 1) {
      for (let c = b + 1; c < players.length - 1; c += 1) {
        for (let d = c + 1; d < players.length; d += 1) {
          const items = [players[a], players[b], players[c], players[d]];
          const pairing = findBestPairing(items, partnerCounts, opponentCounts, ruleOptions);
          if (ruleOptions.avoidMaleVsFemale && pairing.genderScore >= 10000) continue;
          candidates.push(buildRotationCandidate(items, pairing, 0, matchIndex, allPlayers));
        }
      }
    }
  }
  return candidates;
}

function buildRotationCandidate(items, pairing, priority, matchIndex = 0, allPlayers = items) {
  const candidate = buildCandidate(items, priority);
  const selectedIds = new Set(items.map((item) => item._id));
  const projectedCounts = allPlayers.map((item) => (item.tmpPlayCount || 0) + (selectedIds.has(item._id) ? 1 : 0));
  const nextStreaks = items.map((item) => item.tmpLastMatchIndex === matchIndex - 1
    ? (item.tmpConsecutiveCount || 0) + 1
    : 1);
  return {
    ...candidate,
    pairing,
    projectedSpread: Math.max(...projectedCounts) - Math.min(...projectedCounts),
    projectedMax: Math.max(...projectedCounts),
    thirdStraightCount: nextStreaks.filter((count) => count >= 3).length,
    consecutiveMax: Math.max(...nextStreaks),
    consecutiveTotal: nextStreaks.reduce((sum, count) => sum + count, 0),
    repeatMax: pairing.repeatMax,
    repeatTotal: pairing.repeatTotal,
    newPairCount: pairing.newPairCount,
    opponentRepeatMax: pairing.opponentRepeatMax,
    opponentRepeatTotal: pairing.opponentRepeatTotal,
    genderScore: pairing.genderScore,
    random: Math.random()
  };
}

function compareRotationCandidate(a, b) {
  return (a.projectedSpread - b.projectedSpread)
    || (a.thirdStraightCount - b.thirdStraightCount)
    || (a.genderScore - b.genderScore)
    || (a.repeatMax - b.repeatMax)
    || (a.repeatTotal - b.repeatTotal)
    || (a.opponentRepeatMax - b.opponentRepeatMax)
    || (a.opponentRepeatTotal - b.opponentRepeatTotal)
    || (b.newPairCount - a.newPairCount)
    || (a.consecutiveMax - b.consecutiveMax)
    || (a.projectedMax - b.projectedMax)
    || (a.total - b.total)
    || (a.consecutiveTotal - b.consecutiveTotal)
    || (a.spread - b.spread)
    || (a.random - b.random);
}

function pairPlayers(players, partnerCounts = {}, opponentCounts = {}, ruleOptions = {}) {
  const best = findBestPairing(players, partnerCounts, opponentCounts, ruleOptions);
  return { team1: best.team1, team2: best.team2 };
}

function findBestPairing(players, partnerCounts = {}, opponentCounts = {}, ruleOptions = {}) {
  const options = [
    [[players[0], players[1]], [players[2], players[3]]],
    [[players[0], players[2]], [players[1], players[3]]],
    [[players[0], players[3]], [players[1], players[2]]]
  ];
  let best = null;
  options.forEach((option) => {
    const candidate = buildPairingCandidate(option[0], option[1], partnerCounts, opponentCounts, ruleOptions);
    if (!best || comparePairingCandidate(candidate, best) < 0) {
      best = candidate;
    }
  });
  return best;
}

function buildPairingCandidate(team1, team2, partnerCounts, opponentCounts, ruleOptions = {}) {
  const repeatCounts = ruleOptions.preferNewPartner ? [
    getPartnerCount(partnerCounts, team1),
    getPartnerCount(partnerCounts, team2)
  ] : [0, 0];
  const opponentRepeatCounts = ruleOptions.preferNewOpponent ? getOpponentCounts(opponentCounts, team1, team2) : [0];
  const genderScore = pairingScore(team1, team2, ruleOptions);
  return {
    team1,
    team2,
    genderScore,
    repeatMax: Math.max(...repeatCounts),
    repeatTotal: repeatCounts.reduce((sum, count) => sum + count, 0),
    newPairCount: repeatCounts.filter((count) => count === 0).length,
    opponentRepeatMax: Math.max(...opponentRepeatCounts),
    opponentRepeatTotal: opponentRepeatCounts.reduce((sum, count) => sum + count, 0),
    random: Math.random()
  };
}

function comparePairingCandidate(a, b) {
  return (a.genderScore - b.genderScore)
    || (a.repeatMax - b.repeatMax)
    || (a.repeatTotal - b.repeatTotal)
    || (a.opponentRepeatMax - b.opponentRepeatMax)
    || (a.opponentRepeatTotal - b.opponentRepeatTotal)
    || (b.newPairCount - a.newPairCount)
    || (a.random - b.random);
}

function pairingScore(team1, team2, ruleOptions = {}) {
  const type1 = teamGenderType(team1);
  const type2 = teamGenderType(team2);
  if (ruleOptions.avoidMaleVsFemale && isMaleVsFemale(type1, type2)) return 10000;
  if (!ruleOptions.preferMixedDoubles) return 0;
  if (type1 === 'mixed' && type2 === 'mixed') return 0;
  if (type1 === 'mixed' || type2 === 'mixed') return 2;
  if (type1 === type2) return 4;
  return 6;
}

function teamGenderType(team) {
  const genders = team.map(genderOf);
  const maleCount = genders.filter((item) => item === 'male').length;
  const femaleCount = genders.filter((item) => item === 'female').length;
  if (maleCount === 2) return 'male';
  if (femaleCount === 2) return 'female';
  return 'mixed';
}

function fixedTeamGenderType(team) {
  return teamGenderType(team.players || []);
}

function isMaleVsFemale(type1, type2) {
  return (type1 === 'female' && type2 === 'male') || (type1 === 'male' && type2 === 'female');
}

function addPartnerCount(partnerCounts, team) {
  const key = partnerKey(team);
  partnerCounts[key] = (partnerCounts[key] || 0) + 1;
}

function getPartnerCount(partnerCounts, team) {
  return partnerCounts[partnerKey(team)] || 0;
}

function partnerKey(team) {
  return team.map((item) => item._id).sort().join('__');
}

function addOpponentCount(opponentCounts, team1, team2) {
  team1.forEach((player1) => {
    team2.forEach((player2) => {
      const key = opponentKey(player1, player2);
      opponentCounts[key] = (opponentCounts[key] || 0) + 1;
    });
  });
}

function getOpponentCounts(opponentCounts, team1, team2) {
  const counts = [];
  team1.forEach((player1) => {
    team2.forEach((player2) => {
      counts.push(opponentCounts[opponentKey(player1, player2)] || 0);
    });
  });
  return counts.length ? counts : [0];
}

function opponentKey(player1, player2) {
  return [player1 && player1._id, player2 && player2._id].filter(Boolean).sort().join('__');
}

function genderOf(item) {
  return item && item.gender === 'female' ? 'female' : 'male';
}

function takeLeast(list, count) {
  if (list.length < count) return [];
  return shuffle(list.slice())
    .sort((a, b) => (a.tmpPlayCount || 0) - (b.tmpPlayCount || 0))
    .slice(0, count);
}

function enrichTeams(teams, players) {
  const playerMap = {};
  players.forEach((player) => {
    playerMap[player._id] = player;
  });
  return teams.map((team) => ({
    ...team,
    players: (team.playerIds || [])
      .map((playerId) => playerMap[playerId])
      .filter(Boolean)
      .map(simplePlayer)
  }));
}

function buildPlayerTeam(players) {
  return {
    name: players.map((item) => item.name).join(' / '),
    playerIds: players.map((item) => item._id),
    players: players.map(simplePlayer)
  };
}

function buildFixedTeam(team) {
  return {
    teamId: team._id,
    name: team.name,
    playerIds: team.playerIds || [],
    players: team.players || []
  };
}

function simplePlayer(item) {
  return { _id: item._id, name: item.name, avatar: item.avatar, gender: item.gender || 'male' };
}

function shuffle(list) {
  return list.map((item) => ({ item, sort: Math.random() })).sort((a, b) => a.sort - b.sort).map(({ item }) => item);
}

function normalizeCourtCount(value) {
  const count = Number(value) || 1;
  return Math.min(Math.max(count, 1), 6);
}

function buildShuffledCourtNos(courtCount) {
  return shuffle(Array.from({ length: normalizeCourtCount(courtCount) }, (_, index) => index + 1));
}

function normalizeBatchCount(value) {
  const count = Number(value);
  if (!Number.isInteger(count) || count <= 0) return null;
  return Math.min(count, 50);
}

function normalizeAvoidMaleVsFemale(mode, value) {
  if (mode === 'mixed_match') return true;
  if (mode === 'fixed_team' || mode === 'singles') return false;
  if (typeof value === 'boolean') return value;
  return true;
}

function shouldAvoidMaleVsFemale(activity) {
  return normalizeAvoidMaleVsFemale(activity && activity.mode, activity && activity.avoidMaleVsFemale);
}

function getMatchRuleOptions(activity) {
  const mode = activity && activity.mode;
  return {
    avoidMaleVsFemale: shouldAvoidMaleVsFemale(activity),
    preferMixedDoubles: normalizeRuleSwitch(activity && activity.preferMixedDoubles, mode !== 'fixed_team'),
    preferNewPartner: normalizeRuleSwitch(activity && activity.preferNewPartner, mode !== 'fixed_team'),
    preferNewOpponent: normalizeRuleSwitch(activity && activity.preferNewOpponent, true)
  };
}

function normalizeRuleSwitch(value, defaultValue) {
  if (typeof value === 'boolean') return value;
  return defaultValue;
}

function normalizeFixedTeamScheduleType(value) {
  return ['single', 'double', 'group_knockout'].includes(value) ? value : 'single';
}

function buildFairnessSummary(activity, matches) {
  const list = matches || [];
  const unitCounts = {};
  const batchDuplicates = [];
  const badGenderMatches = [];
  list.forEach((match) => {
    const unitIds = activity.mode === 'fixed_team'
      ? [match.team1 && match.team1.teamId, match.team2 && match.team2.teamId].filter(Boolean)
      : []
        .concat((match.team1 && match.team1.playerIds) || [])
        .concat((match.team2 && match.team2.playerIds) || []);
    unitIds.forEach((id) => {
      unitCounts[id] = (unitCounts[id] || 0) + 1;
    });
    if (activity.mode !== 'ab_group' && activity.mode !== 'singles') {
      const type1 = teamGenderType((match.team1 && match.team1.players) || []);
      const type2 = teamGenderType((match.team2 && match.team2.players) || []);
      if (isMaleVsFemale(type1, type2)) badGenderMatches.push(match.round);
    }
  });

  const batchMap = {};
  list.forEach((match) => {
    const key = `${match.group || 'none'}_${match.batchRound || 1}`;
    const unitIds = activity.mode === 'fixed_team'
      ? [match.team1 && match.team1.teamId, match.team2 && match.team2.teamId].filter(Boolean)
      : []
        .concat((match.team1 && match.team1.playerIds) || [])
        .concat((match.team2 && match.team2.playerIds) || []);
    batchMap[key] = batchMap[key] || [];
    const duplicates = unitIds.filter((id) => batchMap[key].includes(id));
    if (duplicates.length) batchDuplicates.push({ batch: key, duplicates });
    batchMap[key].push(...unitIds);
  });

  const counts = Object.values(unitCounts);
  const min = counts.length ? Math.min(...counts) : 0;
  const max = counts.length ? Math.max(...counts) : 0;
  const courtCount = Object.keys(list.reduce((map, match) => {
    map[match.courtLabel || match.courtNo || 1] = true;
    return map;
  }, {})).length;

  return {
    totalMatches: list.length,
    totalBatches: Object.keys(batchMap).length,
    courtCount,
    minPlayCount: min,
    maxPlayCount: max,
    duplicateInBatch: batchDuplicates.length,
    avoidMaleVsFemale: shouldAvoidMaleVsFemale(activity),
    badGenderMatchCount: badGenderMatches.length,
    preferMixedDoubles: normalizeRuleSwitch(activity && activity.preferMixedDoubles, activity.mode !== 'fixed_team' && activity.mode !== 'singles'),
    preferNewPartner: normalizeRuleSwitch(activity && activity.preferNewPartner, activity.mode !== 'fixed_team' && activity.mode !== 'singles'),
    preferNewOpponent: normalizeRuleSwitch(activity && activity.preferNewOpponent, true),
    fixedTeamScheduleType: activity.mode === 'fixed_team' ? normalizeFixedTeamScheduleType(activity.fixedTeamScheduleType) : '',
    text: buildFairnessText(activity, list.length, min, max, batchDuplicates.length, badGenderMatches.length)
  };
}

function buildFairnessText(activity, totalMatches, min, max, duplicateCount, badGenderCount) {
  const parts = [`已生成 ${totalMatches} 场`];
  if (activity.mode === 'singles') {
    parts.push('单打一对一');
    parts.push(`每人约 ${min === max ? min : `${min}-${max}`} 场`);
  } else if (activity.mode === 'ab_group') {
    parts.push('同步双打对位');
    parts.push(`每人 ${min === max ? min : `${min}-${max}`} 局`);
  } else if (activity.mode === 'fixed_team') {
    const typeText = {
      single: '单循环',
      double: '双循环',
      group_knockout: '小组赛+淘汰赛'
    }[normalizeFixedTeamScheduleType(activity.fixedTeamScheduleType)];
    parts.push(typeText);
    parts.push(`每组约 ${min === max ? min : `${min}-${max}`} 场`);
  } else {
    parts.push(`每人约 ${min === max ? min : `${min}-${max}`} 场`);
  }
  parts.push(duplicateCount ? '同批次存在重复，请检查' : '同批次不重复');
  if (activity.mode !== 'fixed_team' && activity.mode !== 'ab_group' && activity.mode !== 'singles') {
    if (shouldAvoidMaleVsFemale(activity)) {
      parts.push(badGenderCount ? '存在男双/女双对阵' : '已规避男双打女双');
    } else {
      parts.push('允许自由性别匹配');
    }
  }
  if (activity.mode !== 'fixed_team' && activity.mode !== 'ab_group' && activity.mode !== 'singles') {
    if (normalizeRuleSwitch(activity.preferMixedDoubles, true)) parts.push('优先混双');
    if (normalizeRuleSwitch(activity.preferNewPartner, true)) parts.push('优先新搭档');
    if (normalizeRuleSwitch(activity.preferNewOpponent, true)) parts.push('优先新对手');
  }
  return parts.join(' · ');
}

function normalizeCourtLabels(labels, courtCount) {
  const source = Array.isArray(labels) ? labels : [];
  const normalized = [];
  for (let index = 0; index < courtCount; index += 1) {
    const value = String(source[index] || '').trim();
    normalized.push(value || `${index + 1}`);
  }
  return normalized;
}

function getCourtLabel(labels, courtNo) {
  const value = labels && labels[courtNo - 1];
  return String(value || courtNo || 1).trim();
}

const abSchedule = (()=>{
const DEFAULT_CYCLE_COUNT = 1;

function buildABOpponentSchedule(activity, sourcePlayers, courtCount = 1, courtLabels = []) {
  const groupA = sortBySignup(sourcePlayers.filter((item) => item.group === 'A'));
  const groupB = sortBySignup(sourcePlayers.filter((item) => item.group === 'B'));
  if (!groupA.length || !groupB.length) throw new Error('请先将人员安排到 A、B 两组');
  if (groupA.length < 2 || groupA.length !== groupB.length) {
    throw new Error('A、B 两组至少各 2 人且人数相等，才能进行对位双打');
  }

  const cycleCount = normalizeCycleCount(activity.rotationBatchCount) || DEFAULT_CYCLE_COUNT;
  const rotationRounds = buildABRotationRounds(groupA.length);
  const matches = [];

  for (let cycleIndex = 0; cycleIndex < cycleCount; cycleIndex += 1) {
    for (let rotationIndex = 0; rotationIndex < rotationRounds.length; rotationIndex += 1) {
      const slotPairs = rotationRounds[rotationIndex];
      const courtTotal = normalizeCourtCount(courtCount);
      const batchesPerRound = Math.ceil(slotPairs.length / courtTotal);

      for (let batchIndex = 0; batchIndex < batchesPerRound; batchIndex += 1) {
        const courtNos = buildShuffledCourtNos(courtTotal);
        const start = batchIndex * courtTotal;
        const end = Math.min(start + courtTotal, slotPairs.length);

        for (let pairIndex = start; pairIndex < end; pairIndex += 1) {
          const [leftIndex, rightIndex] = slotPairs[pairIndex];
          const team1Players = [groupA[leftIndex], groupA[rightIndex]];
          const team2Players = [groupB[leftIndex], groupB[rightIndex]];
          const courtNo = courtNos[pairIndex - start];
          const selectedIds = team1Players.concat(team2Players).map((item) => item._id);

          matches.push({
            activityId: activity._id,
            mode: activity.mode,
            group: 'AB',
            round: matches.length + 1,
            rotationRound: cycleIndex * rotationRounds.length + rotationIndex + 1,
            batchRound: (cycleIndex * rotationRounds.length + rotationIndex) * batchesPerRound + batchIndex + 1,
            courtNo,
            courtLabel: getCourtLabel(courtLabels, courtNo),
            team1: buildPlayerTeam(team1Players),
            team2: buildPlayerTeam(team2Players),
            waitingPlayers: sourcePlayers.filter((item) => !selectedIds.includes(item._id)).map(simplePlayer)
          });
        }
      }
    }
  }

  return matches;
}

function buildABRotationRounds(playerCount) {
  const slots = Array.from({ length: playerCount }, (_, index) => index);
  if (slots.length % 2) slots.push(null);
  const rounds = [];

  for (let roundIndex = 0; roundIndex < slots.length - 1; roundIndex += 1) {
    const pairs = [];
    for (let index = 0; index < slots.length / 2; index += 1) {
      const left = slots[index];
      const right = slots[slots.length - 1 - index];
      if (left !== null && right !== null) pairs.push([left, right]);
    }
    rounds.push(pairs);
    slots.splice(1, 0, slots.pop());
  }

  return rounds;
}

function sortBySignup(list) {
  return list.slice().sort((a, b) => {
    const at = new Date(a.createdAt || 0).getTime();
    const bt = new Date(b.createdAt || 0).getTime();
    return (at - bt) || String(a._id).localeCompare(String(b._id));
  });
}

function buildPlayerTeam(players) {
  return {
    name: players.map((item) => item.name).join(' / '),
    playerIds: players.map((item) => item._id),
    players: players.map(simplePlayer)
  };
}

function simplePlayer(item) {
  return { _id: item._id, name: item.name, avatar: item.avatar, gender: item.gender || 'male' };
}

function normalizeCycleCount(value) {
  const count = Number(value);
  if (!Number.isInteger(count) || count <= 0) return null;
  return Math.min(count, 50);
}

function normalizeCourtCount(value) {
  const count = Number(value) || 1;
  return Math.min(Math.max(count, 1), 6);
}

function buildShuffledCourtNos(courtCount) {
  return shuffle(Array.from({ length: courtCount }, (_, index) => index + 1));
}

function getCourtLabel(labels, courtNo) {
  return String((labels && labels[courtNo - 1]) || courtNo || 1).trim();
}

function shuffle(list) {
  return list.map((item) => ({ item, sort: Math.random() })).sort((a, b) => a.sort - b.sort).map(({ item }) => item);
}

return buildABOpponentSchedule;})();

// Local adapter: only roster + rules cross the JavaScriptCore boundary.
function localSchedule(raw) {
  const a = JSON.parse(raw), labels = a.courts, n = labels.length;
  const players = a.players.map((p,i)=>({...p,_id:String(i),createdAt:i+1}));
  const args = [a,players,n,labels];
  let matches;
  switch(a.mode) {
    case 'singles': matches=buildSinglesSchedule(...args); break;
    case 'rotation': matches=buildRotationSchedule(a,players,'none',n,labels); break;
    case 'mixed_match': matches=buildMixedMatchSchedule(...args); break;
    case 'ab_group': matches=abSchedule(...args); break;
    case 'fixed_team': {
      const teams=[];
      for(let i=0;i<players.length;i+=2) {
        const team=buildPlayerTeam(players.slice(i,i+2));
        teams.push({...team,_id:'team'+i});
      }
      matches=buildFixedTeamSchedule(a,teams,n,labels);
      break;
    }
    default: throw Error('请选择赛制');
  }
  if(!matches.length) throw Error('无法排阵，请检查名单及规则');
  const seen = new Set();
  return JSON.stringify(matches.map(m=>{
    const left=m.team1.playerIds.map(Number), right=m.team2.playerIds.map(Number);
    for(const id of [...left,...right]) {
      const key=m.batchRound+':'+id;
      if(seen.has(key)) throw Error('同轮人员冲突，请重新排阵');
      seen.add(key);
    }
    return {round:m.batchRound,court:String(m.courtLabel),left,right,stage:m.stage||''};
  }));
}
