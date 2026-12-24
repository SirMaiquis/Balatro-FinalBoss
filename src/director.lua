--- The director: turns game events into encounter decisions and drives dialogue, music and FX.
local Dir = {}
Dir.INTRO_DELAY = 1.5 -- seconds after the blind is set, so the chip has landed
Dir.WEAK_LAUGH_DELAY = 0.5 -- seconds between the flinch of a weak hit and the laugh
Dir.pending = nil     -- reaction to the last scored hand, waiting for the score to land (never saved)

--- Scores may be big numbers (tables: Talisman, Amulet) or strings; logic.lua only ever sees plain
--- numbers. Dir.read: the plain number, or nil when it cannot be read (logic.read_number), for the
--- score-sensitive paths (the hand's outcome, the live fear scale). Dir.num: the same, 0 when unreadable,
--- for the call sites that just need a number.
local function read(x)
  return FinalBoss.logic.read_number(x, type(to_number) == 'function' and to_number or nil)
end

local function num(x)
  return read(x) or 0
end

Dir.read = read
Dir.num = num

local function fight_numbers(blind)
  return num(G.GAME.chips), num(blind.chips)
end

local function stage_of(total, required)
  return FinalBoss.logic.wound_stage(FinalBoss.logic.hp_fraction(total, required))
end

function Dir.enabled()
  local st = G.GAME and G.GAME.FinalBoss
  return not (st and st.disabled_for_run)
end

function Dir.vars(blind)
  return {blind.loc_name or (blind.config.blind and blind.config.blind.name) or '?'}
end

--- The `line` hook's info (1.3.1): a fresh plain table of live values, read as the line is chosen
--- (registry.resolve). Every field is nil-safe; tier, showdown and won need this boss's encounter.
--- 1.4: chips_before, the round score before the hand being resolved (booked at context.after, so it
--- holds while the hand scores and while its reaction is said, which runs after Dir.pending is taken;
--- nil before the first hand or when unreadable); lucky ({cards, dollars, joker}: the Lucky tally of
--- the same hand, observe.on_luck, a fresh copy; nil before the first hand).
local function lucky_copy(l)
  if type(l) ~= 'table' then return nil end
  return {cards = l.cards or 0, dollars = l.dollars or 0, joker = l.joker}
end

function Dir.line_info(blind_key)
  local game = G and G.GAME or {}
  local st = game.FinalBoss or {}
  local enc = st.encounter
  if not (enc and enc.key == blind_key) then enc = nil end
  local cr = game.current_round or {}
  return {
    blind = blind_key,
    tier = enc and enc.tier,
    showdown = enc and enc.showdown,
    ante = game.round_resets and game.round_resets.ante,
    hands_left = cr.hands_left,
    discards_left = cr.discards_left,
    hands_played = cr.hands_played,
    dollars = num(game.dollars),
    chips = num(game.chips),
    required = num(game.blind and game.blind.chips),
    hand_type = game.last_hand_played,
    won = enc ~= nil and enc.win_hand ~= nil,
    lost = st.lost_to ~= nil and st.lost_to == blind_key,
    chips_before = enc and enc.chips_before,
    lucky = enc and lucky_copy(enc.hand_luck),
  }
end

local function current(blind_key)
  local st = FinalBoss.util.state()
  local enc = st.encounter
  local blind = G.GAME.blind
  if not enc or enc.tier == 'none' or not blind or not blind.config.blind then return nil end
  if blind_key and blind.config.blind.key ~= blind_key then return nil end
  return enc, blind, st
end

function Dir.on_blind_set(blind)
  local st = FinalBoss.util.state()
  FinalBoss.dialogue.reset(blind)
  FinalBoss.moves.on_blind_set()
  FinalBoss.memory.unpresent()
  FinalBoss.avatar.set_hud_tremble(false) -- 1.3 fear: a new chip is calm
  local proto = blind.config.blind or {}
  if not proto.key then st.encounter = nil; return end
  local entry = FinalBoss.registry.get(proto.key)
  local is_showdown = (proto.boss and proto.boss.showdown) and true or false
  local ante = G.GAME.round_resets.ante
  st.max_ante = math.max(st.max_ante or ante, ante)
  local tier = FinalBoss.logic.decide_tier{
    is_boss = blind.boss and true or false,
    is_showdown = is_showdown,
    entry_tier = entry.tier,
    ante = ante,
    max_ante = st.max_ante,
    min_ante = FinalBoss.config.min_ante,
  }
  local cinematic = (tier == 'full' and is_showdown and FinalBoss.config.cinematic) and true or false
  st.encounter = {key = proto.key, tier = tier, fired = {}, track = nil,
    last_variant = {}, ended = false, last_hand_seen = nil, showdown = is_showdown, cinematic = cinematic,
    -- 1.1 phases: enc.phase (nil = phase I) and the twist state are plain saved data. Twists need
    -- phases, so they follow cinematics.
    twists_on = (cinematic and FinalBoss.config.phase_twists) and true or false,
    twists = {applied = {}, leaf_sold = false}}
  -- 1.1 memory: one fight per boss encounter, recorded at blind set (Continue never re-records).
  local enc = st.encounter
  enc.boss = blind.boss and true or false
  if enc.boss then
    FinalBoss.memory.on_fight(proto.key)
    enc.last = FinalBoss.memory.last(proto.key)
    enc.nemesis = FinalBoss.memory.is_nemesis(proto.key)
    -- Cinematic showdowns present the nemesis when the avatar lands (cinematic.spawn_stage).
    if not cinematic then FinalBoss.memory.present(blind) end
    -- 1.2: the intro jab, from the run as it is now. Bookkeeping only: a failure loses the jab
    -- (logged), never the encounter.
    local ok, err = pcall(FinalBoss.observe.on_blind_set, enc)
    if not ok then
      enc.jab = nil
      FinalBoss.util.log('warn', 'run observation failed: ' .. tostring(err))
    end
  end
  st.lost_to = nil
  if tier == 'none' then Dir.schedule_start(proto.key); return end
  if tier == 'full' then
    st.encounter.track = FinalBoss.music.pick_track(entry)
    FinalBoss.fx.play(entry.fx.intro, blind)
    if is_showdown then FinalBoss.arena.start(blind, 0) end
    if st.encounter.cinematic then
      FinalBoss.cinematic.play_intro(blind,
        function() FinalBoss.util.guard('intro', Dir.play_intro, proto.key) end)
      return
    end
  end
  G.E_MANAGER:add_event(Event({trigger = 'after', delay = Dir.INTRO_DELAY, timer = 'REAL',
    blocking = false, blockable = false,
    func = function() FinalBoss.util.guard('intro', Dir.play_intro, proto.key); return true end}))
end

--- No intro will play: the boss's start move comes INTRO_DELAY after the blind is set (the chip
--- has landed). With an intro, Dir.play_intro starts it when the intro ends.
function Dir.schedule_start(blind_key)
  G.E_MANAGER:add_event(Event({trigger = 'after', delay = Dir.INTRO_DELAY, timer = 'REAL',
    blocking = false, blockable = false,
    func = function() FinalBoss.util.guard('start_move', FinalBoss.moves.start, blind_key); return true end}))
end

function Dir.play_intro(blind_key)
  local enc, blind = current(blind_key)
  local O = FinalBoss.observe
  local jab_step -- the intro step that says the run jab (nil: no jab in this intro)
  -- When the intro ends (or never starts): the letterbox retracts (a no-op without bars) and the
  -- boss performs its start move (moves.start runs once per encounter). shown: how many intro lines
  -- the player saw (dialogue.end_intro); the jab becomes the run's last jab only if it was one of them.
  local function finish(shown)
    if jab_step and (shown or 0) >= jab_step then O.mark_said(enc) end
    FinalBoss.cinematic.retract_bars()
    FinalBoss.moves.start(blind_key)
  end
  if not enc or not FinalBoss.config.dialogue or blind.disabled then return finish() end
  -- A hand is already being played (the delayed intro came late): skip the intro for this
  -- encounter rather than start it only to cut it at once.
  if G.STATES and G.STATE == G.STATES.HAND_PLAYED then return finish() end
  local steps = {}
  -- 1.1 memory: a rematch or nemesis line may replace the name line (full) or the intro (light).
  -- 1.2: the run jab replaces the threat.
  local jab_moment = (enc.jab and not enc.jab_said) and enc.jab.moment or nil
  local plan, threat = FinalBoss.logic.apply_jab(FinalBoss.logic.intro_plan{tier = enc.tier,
    memory = FinalBoss.config.memory, last = enc.last, nemesis = enc.nemesis, roll = math.random()}, jab_moment)
  for i, moment in ipairs(plan) do
    local jab = i == threat and moment ~= 'intro'
    local key = FinalBoss.registry.resolve(enc.key, moment, enc.last_variant, jab and O.jab_opts(enc) or nil)
    if not key and jab then -- no line for this jab: the threat after all
      jab = false
      key = FinalBoss.registry.resolve(enc.key, 'intro', enc.last_variant)
    end
    if key then
      steps[#steps + 1] = {key = key, vars = jab and O.jab_vars(enc, blind) or Dir.vars(blind)}
      -- Never replayed (a Continue never reruns the intro); booked as the last jab once shown (finish).
      if jab then enc.jab_said, jab_step = true, #steps end
    end
  end
  if #steps == 0 then return finish() end
  local entry = FinalBoss.registry.get(enc.key)
  FinalBoss.dialogue.play_sequence(blind, steps,
    FinalBoss.logic.line_duration(FinalBoss.config.intro_speed), entry.voice.pitch, finish)
end

--- Continuing a saved run: restore FX and stage for an unfinished full encounter, never replay the intro.
function Dir.on_blind_loaded(blind)
  FinalBoss.dialogue.reset(blind) -- a loaded blind never has a live bubble
  local enc = (G.GAME.FinalBoss or {}).encounter
  -- 1.1: the nemesis presentation is visual, so rebuild it (HUD now; the avatar's aura below).
  -- present() checks the encounter: this blind, nemesis, not over, Boss memory on.
  FinalBoss.memory.unpresent()
  FinalBoss.memory.present(blind)
  -- Curse marks (any tier) come back on the cursed cards already in hand. Visual only: a failure is
  -- logged and the rest of the restore still runs.
  local ok, err = pcall(FinalBoss.moves.restore_marks, blind)
  if not ok then FinalBoss.util.log('warn', 'curse mark restore failed: ' .. tostring(err)) end
  if not enc or enc.tier ~= 'full' or enc.ended then return end
  if not (blind.config.blind and blind.config.blind.key == enc.key) then return end
  FinalBoss.fx.resume(blind)
  if not enc.showdown then return end
  local total, required = fight_numbers(blind)
  if total >= required then return end -- saved in the round summary: the fight is already won
  local stage = stage_of(total, required)
  FinalBoss.arena.start(blind, stage)
  if enc.cinematic and FinalBoss.config.cinematic then
    FinalBoss.avatar.spawn(blind, {fall = false})
    FinalBoss.avatar.set_wound(stage)
    FinalBoss.hpbar.create(FinalBoss.avatar.anchor(), blind, total, required)
    FinalBoss.phases.restore(enc, blind) -- after spawn and create: stance aura and phase marker
    FinalBoss.memory.present(blind) -- the avatar is back: its crimson aura replaces the HUD tag
  end
end

--- 1.4 near miss: the moment ('near_miss' | 'one_chip', logic.near_miss_moment) when the run just ended
--- on enc's boss, lost on its last hand (st.lost_to, Dir.on_hand_after) by a readable score; else nil.
--- Only called on a real game over: on_round_end runs after vanilla's end-of-round event, where Mr.
--- Bones (card.lua: context.game_over and chips / requirement >= 0.25, not debuffed) and any other
--- smods save (SMODS.saved) have already kept the run going, so a run they save never gets here.
--- The final score is vanilla's own (G.GAME.chips, what end_round compared); a last hand whose
--- outcome was unknown (enc.unknown_hand, logic.hand_outcome) or an unreadable number says nothing.
function Dir.near_miss(enc, st)
  if not (enc and enc.boss and enc.tier and enc.tier ~= 'none') then return nil end
  if st.lost_to ~= enc.key or enc.unknown_hand ~= nil then return nil end
  local blind = G.GAME.blind
  local proto = blind and blind.config and blind.config.blind
  if not (proto and proto.key == enc.key) then return nil end
  return FinalBoss.logic.near_miss_moment(read(G.GAME.chips), read(blind.chips))
end

--- Runs after vanilla's end-of-round event, so Mr. Bones saves are resolved.
function Dir.on_round_end()
  Dir.flush_pending()
  FinalBoss.phases.reset() -- (the twist clean-up runs ungated in hooks.lua's end_round wrap)
  local st = FinalBoss.util.state()
  local enc = st.encounter
  local over = G.STATE == G.STATES.GAME_OVER
  if enc and over then
    enc.ended = true
    if enc.boss and not enc.recorded then
      if FinalBoss.memory.on_loss(enc.key) then enc.recorded = true end -- this boss ended the run
    end
  end
  FinalBoss.memory.unpresent() -- after the loss is recorded (memory's safe: a visual error is only logged)
  -- 1.4: died to a small or big blind (vanilla's have no config.blind.boss): the upcoming boss mocks
  -- it from the game-over screen. Not a loss to anyone: nothing above was recorded for it.
  local proto = G.GAME.blind and G.GAME.blind.config and G.GAME.blind.config.blind
  local early = over and proto and not proto.boss
  local near = nil -- 1.4: the near-miss moment said on the game-over screen (Dir.near_miss)
  if early then
    FinalBoss.util.guard('early_loss', FinalBoss.moments.on_early_loss)
  end
  if not enc then return end
  if over then
    FinalBoss.avatar.set_hud_tremble(false)
    FinalBoss.fx.stop()
    FinalBoss.arena.stop(true)
    if enc.cinematic then
      FinalBoss.dialogue.end_intro()
      FinalBoss.dialogue.hide(G.GAME.blind) -- no bubble at the game-over screen: Jimbo has the line
      FinalBoss.cinematic.game_over(FinalBoss.registry.get(enc.key).voice.pitch)
    end
    -- After the showdown avatar starts gloating: a near miss hooks its laugh into that gloat.
    near = Dir.near_miss(enc, st)
    if near then FinalBoss.util.guard('near_miss', FinalBoss.moments.on_near_miss, enc.key, near) end
  else
    st.lost_to = nil
  end
  FinalBoss.dialogue.end_intro()
  -- An early loss's line is on the gloat chip and hides itself (moments.on_early_loss); a small or
  -- big blind has no bubble of its own, and this hide would cut that line.
  if early then return end
  -- A near miss's line comes on the gloat chip after Jimbo and its laugh (~4 s REAL): the 3 s tail
  -- hide below (dialogue.hide drops the late bubble whatever its host) is never queued for it. The
  -- fight's own bubble goes now instead (the game-over dim covers it anyway).
  if near then
    FinalBoss.util.guard('hide_bubble', FinalBoss.dialogue.hide, G.GAME.blind)
    return
  end
  local blind = G.GAME.blind
  G.E_MANAGER:add_event(Event({trigger = 'after', delay = 3, timer = 'REAL', blocking = false, blockable = false,
    func = function() FinalBoss.util.guard('hide_bubble', FinalBoss.dialogue.hide, blind); return true end}))
end

--- opts: force (no once-per-blind check, no cooldown), line (say another moment's line for this
--- moment: 1.1 the nemesis's defeat line; 1.2 a Chicot counter jab; 1.3 the fear line; it falls back to
--- the moment's own line when it has none), skip_boss (with line: logic.resolve_prefix skips the boss
--- level), vars (the line's vars; default Dir.vars), hand (the hand the line is said on; default the
--- current hand id, G.GAME.current_round.hands_played), free (1.2 poke and grab lines: no gate and no
--- bookkeeping at all, so fired, the light tier's spacing and the comment caps stay untouched; the line
--- is not forced, so it never cuts a line said in the last REACTION_GAP seconds, and it does not start
--- that gap itself, so a reaction right after it still shows: dialogue.say), nobook (1.3 live fear
--- lines: no gate and no bookkeeping, like free, but said as a real line: with force it cuts the
--- bubble and starts the REACTION_GAP, so a poke or comment right after it cannot replace it).
--- Returns whether the moment fired, and whether a line was shown (false with dialogue off, with no
--- line for it, or when dialogue.say dropped it inside its REACTION_GAP).
function Dir.fire(moment, opts)
  opts = opts or {}
  local enc, blind = current()
  if not enc then return false end
  local L = FinalBoss.logic
  local cr = G.GAME.current_round
  local hand = opts.hand or (cr and cr.hands_played)
  if not opts.force and not opts.free and not opts.nobook then
    -- 1.2 run comments have their own gate (the light tier's spacing and single read, the full-tier
    -- cap, no consecutive hands); every other moment: once per blind, the light tier's spacing.
    local ok
    if L.COMMENTS[moment] then
      ok = L.can_comment{moment = moment, tier = enc.tier, fired = enc.fired, comments = enc.comments,
        last_comment_hand = enc.last_comment_hand, last_line_hand = enc.last_line_hand, hand = hand}
    else
      ok = L.can_fire(moment, enc.tier, enc.fired, hand, enc.last_line_hand)
    end
    if not ok then return false end
  end
  if opts.free or opts.nobook then -- nothing booked
  elseif L.COMMENTS[moment] then
    L.note_comment(enc, moment, hand) -- 1.2 run comments: the light tier's spacing, the caps
  else
    L.note_line(enc, moment, hand)
  end
  if enc.tier == 'full' and (moment == 'big_hand' or moment == 'close') then
    FinalBoss.fx.play('shake', blind)
    FinalBoss.fx.play('flash', blind)
  end
  if not FinalBoss.config.dialogue then return true end
  local key = FinalBoss.registry.resolve(enc.key, opts.line or moment, enc.last_variant,
    opts.line and {skip_boss = opts.skip_boss} or nil)
  if not key and opts.line then key = FinalBoss.registry.resolve(enc.key, moment, enc.last_variant) end
  if not key then return true end
  local entry = FinalBoss.registry.get(enc.key)
  local shown = FinalBoss.dialogue.say(blind, key, opts.vars or Dir.vars(blind), entry.voice.pitch,
    {force = opts.force or L.FORCED_MOMENTS[moment] or false, free = opts.free})
  return true, shown == true
end

--- Whether the round score plus this hand's score reaches the requirement, compared in the numbers'
--- own type (smods' big-number metamethods make + and >= work on them). nil when the compare fails
--- (a missing value, or mixed types Lua cannot compare): logic.hand_outcome falls back to the plain
--- numbers.
local function own_win(blind)
  local ok, res = pcall(function() return G.GAME.chips + SMODS.last_hand_score >= blind.chips end)
  if ok and type(res) == 'boolean' then return res end
  return nil
end

--- context: smods' context.after (scoring_name, full_hand: smods lovely/better_calc.toml:810).
function Dir.on_hand_after(context)
  local enc, blind, st = current()
  if not enc or enc.ended then return end
  local cr = G.GAME.current_round
  -- This hand's id: vanilla counts hands_played up on every play and resets it only at new_round
  -- (functions/state_events.lua:524, :298), so it is monotonic per blind.
  local hands_played = cr.hands_played
  if enc.last_hand_seen == hands_played then return end -- defensive: one evaluation per hand
  FinalBoss.logic.trick_new_turn(enc.tricks) -- 1.3 tricks: each card may get its line again
  Dir.flush_pending() -- a previous hand's reaction updates enc.fired / last_line_hand, read below
  enc.last_hand_seen = hands_played
  -- smods sets the hand's score (under the active scoring calculation) and whether it alone beat the
  -- requirement just before context.after (lovely/scoring_calculation.toml). G.GAME.chips does not
  -- include this hand yet: evaluate_play queues the chip ease, and context.after runs before it.
  -- 1.3.1: plain numbers or nil (unreadable); the win is decided by logic.hand_outcome.
  local delta = read(SMODS.last_hand_score)
  local chips = read(G.GAME.chips)
  local required = read(blind.chips)
  local won, unknown, total = FinalBoss.logic.hand_outcome{oneshot = SMODS.last_hand_oneshot,
    own = own_win(blind), start = chips, delta = delta, required = required}
  local hands_left = cr.hands_left
  -- 1.4 situations. hands_played above is the id, NOT a count of this blind's hands: vanilla queues its
  -- +1 after evaluate_play (functions/state_events.lua:512, :524), so at context.after it does not yet
  -- count this hand; the count with it is hands_played + 1. hands_left is already this hand's -1
  -- (ease_hands_played at play time). A hand that could end as a clutch or comeback holds back the
  -- live fear 1 and 2 lines (observe.fear_tick), so they never spoil its defeat line. Booked here, by
  -- the id fear_tick reads (enc.last_hand_seen): context.after runs inside evaluate_play, before the
  -- score animation events it queued, which is when fear_tick watches the climb.
  local played = hands_played + 1
  local candidate = FinalBoss.logic.situation_candidate{start = chips, required = required,
    hands_left = hands_left, hands_played = played}
  -- A candidate hand whose score turns out unknown loses its live fear 1/2 line (cosmetic; no tier is knowable).
  enc.candidate_hand = candidate and hands_played or nil
  enc.chips_before = chips -- the line hook's chips_before (Dir.line_info) until the next hand
  -- 1.4 luck: what this hand rolled while it scored (observe.on_luck, before context.after); the next
  -- hand starts a fresh tally. hand_luck is the line hook's lucky until the next hand.
  local luck = enc.luck or FinalBoss.logic.new_luck()
  enc.luck = FinalBoss.logic.new_luck()
  enc.hand_luck = luck
  -- Set before the game-over screen picks its quip; cleared in on_round_end if the run continues.
  if hands_left == 0 and not won then st.lost_to = enc.key end
  if won then -- the winning hand (achievements read these at blind_defeated; start may be nil)
    enc.win_start, enc.win_hand, enc.win_hands_left = chips, hands_played, hands_left
  end
  -- The last hand's score was unknown (plain saved data): if the blind is defeated right after it,
  -- that hand won after all (logic.late_win, Dir.on_blind_defeated).
  if unknown then
    enc.unknown_hand, enc.unknown_hands_left = hands_played, hands_left
  else
    enc.unknown_hand, enc.unknown_hands_left = nil, nil
  end
  local moment = FinalBoss.logic.detect_moments{delta = delta, total = total, required = required,
    hands_left = hands_left, fired = enc.fired, tier = enc.tier, hand = hands_played,
    last_line_hand = enc.last_line_hand, won = won, unknown = unknown}
  -- 1.2 run comments: the hand type (vanilla also sets G.GAME.last_hand_played,
  -- functions/state_events.lua:576), how many hands in a row used it, and the cards played.
  local hand_type = (context and context.scoring_name) or G.GAME.last_hand_played
  enc.type_streak = FinalBoss.logic.next_streak(enc.last_type, enc.type_streak, hand_type)
  enc.last_type = hand_type
  local cards = context and context.full_hand
  -- 1.4: the situation the winning hand ended in (logic.win_situation assumes a win: only a known one).
  local situation = nil
  if won and not unknown then
    situation = FinalBoss.logic.win_situation{start = chips, total = total, required = required,
      hands_left = hands_left, hands_played = played}
  end
  -- The reaction waits until the game shows the score (Dir.tick -> logic.score_landed), or the
  -- boss would spoil it. Everything above is decided now.
  -- delta, total and required may be nil (unknown: logic.hand_outcome); every reader checks.
  local p = {start = chips, delta = delta, total = total, required = required, moment = moment,
    won = won, unknown = unknown, enc = enc, blind = blind, t0 = FinalBoss.util.now(), queued_done = false, hand = hands_played,
    hands_left = hands_left, hand_type = hand_type, streak = enc.type_streak, situation = situation,
    luck = luck,
    cards_played = cards and #cards or (G.play and #G.play.cards or 0),
    discards_left = cr.discards_left, discards_used = cr.discards_used}
  Dir.pending = p
  -- Completion signal in queue order: context.after runs inside evaluate_play (state_events.lua)
  -- after it has queued the score display (delay, chips2, the G.GAME.chips ease, the blocking
  -- chip_total ease, the handname clear), so this event appended to the base queue runs after all
  -- of them, at game speed.
  G.E_MANAGER:add_event(Event({func = function()
    FinalBoss.util.guard('score_queued', function() if Dir.pending == p then p.queued_done = true end end)
    return true
  end}))
end

--- Fire a hand's line now, or after the boss's laugh (wait seconds), if the encounter is still on.
local function fire_after(enc, wait, moment, opts)
  if wait <= 0 then Dir.fire(moment, opts); return end
  G.E_MANAGER:add_event(Event({trigger = 'after', delay = wait, timer = 'REAL', blocking = false,
    blockable = false, func = function()
      FinalBoss.util.guard('moment_after_laugh', function()
        local e = current()
        if e and e == enc and not e.ended then Dir.fire(moment, opts) end
      end)
      return true
    end}))
end

Dir.FEAR_SHAKE = 12 -- the terrified crossing's screen jiggle (fx shake; a plain big hand is 4)
Dir.FEAR_JOLT = 0.35 -- the terrified crossing's jolt on the showdown avatar (an interrupt snaps 0.14)

--- The fear scale's visuals (1.3), played at the live crossing (observe.fear_tick) or with the
--- fallback fear line (react). Scared (2): the chip starts to tremble and keeps trembling (the
--- showdown avatar until it is removed, the HUD chip until the blind ends). Terrified (3): a big
--- screen shake and a flash, and the chip cowers with a white flash (logic.fear_reaction). Crossing
--- straight to 3 also starts the tremble. The avatar's tremble rises with the tier (clearly visible
--- at 2, violent at 3, logic.tremble), and at 3 it also gets a long white flash and a hard jolt.
--- Reduced motion: flashes only (fx.shake is a no-op there,
--- the trembles stay still, fear_reaction strips the motion). Screen effects follow config.fx (fx.play).
--- The flash always restores to the boss's own colour (nil), even on the winning hand: the hand is
--- still scoring and the boss still alive, so restoring to the neutral green here would flash the
--- background boss colour -> green -> boss colour again before the death. Only the death and
--- finale flashes restore to the neutral colour (''). Sore (1): nothing. They play with dialogue off too.
function Dir.fear_fx(enc, blind, tier)
  if type(tier) ~= 'number' or tier < 2 then return end
  local V = FinalBoss.avatar
  local reduced = G.SETTINGS.reduced_motion
  if tier >= 3 then
    FinalBoss.fx.play('shake', blind, Dir.FEAR_SHAKE)
    FinalBoss.fx.play('flash', blind)
  end
  local fx = FinalBoss.config.fx -- screen effects off: the plain tremble, no flash or jolt
  if V.exists() then V.set_tremble(fx and tier or 1) else V.set_hud_tremble(true) end
  V.poke(blind, FinalBoss.logic.fear_reaction(tier, reduced), FinalBoss.registry.get(enc.key).voice.pitch)
  if fx and tier >= 3 and V.exists() then
    V.flash(0.5)
    V.jolt(Dir.FEAR_JOLT, 0.6)
  end
end

--- The deferred reaction to a scored hand; dropped if its encounter is gone or over.
local function react(p)
  local enc, blind = current()
  if not enc or enc ~= p.enc or enc.ended then return end
  if FinalBoss.config.dev_mode then
    FinalBoss.util.log('info', ('dev: score landed chips=%s after %.2fs'):format(
      tostring(G.GAME.chips), FinalBoss.util.now() - p.t0))
  end
  local wait = 0 -- a laugh is coming: the line must not overlap it
  -- 1.3.1: a hand whose score could not be read (p.unknown) moves nothing on stage: no hit, no
  -- laugh, no phase; the next readable hand catches up.
  if enc.tier == 'full' and enc.showdown and not p.unknown then
    wait = Dir.stage_hit(enc, blind, p.delta, p.total, p.required, p.moment, p.hand)
    -- 1.1: crossing 50% / 25% transforms the boss. Its phase line replaces this hand's moment line
    -- (the moment stays unfired); the hit, damage number and laugh above still play, and a weak
    -- hit's transformation waits for the laugh (wait) so laugh, roar and line never overlap.
    -- A powerless (disabled) boss gets mad there instead: anger and its disabled line, same rules.
    -- A phase-change hand returns before Dir.hype: its stacked luck gets no LUCKY! (the blind's hype stays free).
    if FinalBoss.phases.check(enc, blind, p, wait) then return end
  end
  -- This hand interrupted the intro: its interrupted line replaces the moment line (the moment
  -- stays unfired, so a later hand can still trigger it), except the defeat line, which always
  -- plays (and may replace the interrupted bubble). The stage hit above still played.
  -- 1.4: an interrupted hand that does not win gets no hype either (its luck line is replaced too, and
  -- the blind's one hype stays for a later hand); a phase change above returned before it, as it is
  -- never a kill. A killing hand is never replaced, so its hype plays below.
  if FinalBoss.logic.moment_replaced(enc.interrupt_hand, p.hand, p.moment) then return end
  local L = FinalBoss.logic
  local kill = p.moment == 'defeat'
  -- 1.4: stacked luck on a hand that does not win: LUCKY! with the meltdown visuals; the hand's own
  -- line (its luck line, or its moment's) is said, not the meltdown line.
  if not kill then Dir.hype(enc, blind, nil, p.luck) end
  if not p.moment then
    -- 1.4: Lucky card payouts or a chance Joker hit: the luck line is this hand's one line, under the
    -- normal gate (logic.can_fire: once per blind, spaced like big_hand). Gated out, the hand may
    -- still get its comment.
    local luck = L.luck_moment(p.luck)
    if luck and L.can_fire(luck, enc.tier, enc.fired, p.hand, enc.last_line_hand) then
      fire_after(enc, wait, luck, {hand = p.hand})
      return
    end
    -- 1.2: a hand that fired nothing else may get a run comment: the weak-hit line (after the
    -- laugh, like a phase line) or a read of how you play. Dir.fire checks the comment gate again
    -- when the line is said.
    local comment = FinalBoss.observe.comment_for(enc, p)
    if comment then fire_after(enc, wait, comment, {hand = p.hand}) end
    return
  end
  -- The nemesis's own defeat line (1.1) always replaces the defeat line, even a fear line said live.
  -- Else observe.fear_line picks it (logic.defeat_choice): a fear line already said on this hand
  -- stands and the defeat line is skipped (the death follows); 1.4: a comeback, clutch or photo
  -- finish (p.situation) beats fear 1 and 2; a tier the live scale never announced gets its fear line
  -- now, with its visuals (Dir.fear_fx, fear lines only); otherwise the plain defeat line. Any of
  -- them is said as the defeat moment, forced like the defeat line.
  -- The 100x death (logic.last_words_due) replaces any of them with the boss's last words, said as
  -- the freeze starts: here with the finale (started by stage_hit above), else by Dir.chip_death.
  -- 1.4 hype (Dir.hype) on a killing hand, from the defeat moment chosen (a luck line is dropped
  -- there): a comeback or clutch melts down and the meltdown line replaces its defeat line; a photo
  -- finish and stacked luck show their text with the defeat line; a 100x kill (fear 3, live or
  -- fallback) is an overkill and the last words stand. A nemesis keeps its own line, but its kill still
  -- plays the hype.
  local O = FinalBoss.observe
  local line = FinalBoss.memory.defeat_line(enc, p.moment)
  local nemesis = line ~= nil
  local choice
  if nemesis then
    if kill then choice = O.defeat_moment(p, enc) end
  else
    line, choice = O.fear_line(p, enc)
    if line and line:find('^fear_') then FinalBoss.util.guard('fear_fx', Dir.fear_fx, enc, blind, enc.fear_said) end
  end
  local h = kill and Dir.hype(enc, blind, choice or 'defeat', p.luck)
  if h and h.meltdown and not nemesis then line = 'meltdown' end
  if not nemesis then
    if kill and L.last_words_due(Dir.death_tier(enc, p.total, p.required)) then
      if enc.finale then Dir.last_words(enc) end
      return
    end
    if line == false then return end
  end
  fire_after(enc, wait, p.moment, {line = line, hand = p.hand})
end

--- The hype (1.4) of a scored hand: logic.hype_for, at most one per blind (enc.hype_said, plain saved
--- data). defeat_moment: the killing hand's defeat moment (O.fear_line's choice, 'defeat' for the plain
--- line), nil when the hand does not win; luck: the hand's tally (logic.luck_stacked). Plays the text,
--- sting and meltdown visuals (FinalBoss.hype.play, which never says a line). Returns the hype
--- ({kind, meltdown}) or nil.
function Dir.hype(enc, blind, defeat_moment, luck)
  local L = FinalBoss.logic
  local h = L.hype_for{said = enc.hype_said, defeat_moment = defeat_moment, stacked = L.luck_stacked(luck)}
  if not h then return nil end
  enc.hype_said = true
  FinalBoss.hype.play(h.kind, {meltdown = h.meltdown, blind = blind, enc = enc})
  return h
end

--- The death a winning hand earns (1.3, logic.death_tier): the fear tier said live this blind, or
--- the final total's (total and required: plain numbers).
function Dir.death_tier(enc, total, required)
  local L = FinalBoss.logic
  return L.death_tier(enc.fear_said, L.fear_tier(total, required))
end

--- The 100x death's last words (1.3): forced, so they replace any bubble, and said like the fear
--- lines (nobook: no gate, nothing booked). With dialogue off nothing is said (Dir.fire); the freeze
--- and the explosion still play.
function Dir.last_words(enc)
  return Dir.fire('last_words', {force = true, nobook = true})
end

--- Run a pending reaction now (blind defeated, round end: keeps the finale / game-over order).
function Dir.flush_pending()
  local p = Dir.pending
  if not p then return end
  Dir.pending = nil
  react(p)
end

local function check_pending()
  local p = Dir.pending
  local hand = G.GAME.current_round and G.GAME.current_round.current_hand
  if not FinalBoss.logic.score_landed(p.start, num(G.GAME.chips), p.delta, hand and hand.handname,
      FinalBoss.util.now() - p.t0, p.queued_done) then return end
  Dir.pending = nil
  FinalBoss.util.guard('score_landed', react, p)
end

--- Stage reactions to a scored hand in a showdown (arena always; avatar when cinematic).
--- Returns the seconds before the hand's dialogue line may start (0 unless the avatar laughs).
function Dir.stage_hit(enc, blind, delta, total, required, moment, hand)
  local stage = stage_of(total, required)
  FinalBoss.arena.on_hit(stage)
  if not enc.cinematic then return 0 end
  local size = FinalBoss.logic.hit_size(delta, required)
  if required ~= nil then FinalBoss.hpbar.update(total, required) end -- unreadable: the bar keeps its last value
  FinalBoss.hpbar.damage(delta, size)
  FinalBoss.avatar.set_wound(stage)
  if moment == 'defeat' then
    -- The defeat line (fired next) shows during the shake. The flag is plain data on the saved
    -- encounter: on_blind_defeated runs seconds later, so the finale's phase is no use there.
    -- 1.3: a crushing win (the fear tier said live, or the final total's) stretches it and
    -- amplifies the death.
    enc.finale = FinalBoss.cinematic.play_finale(blind, Dir.death_tier(enc, total, required)) and true or nil
    return 0
  end
  FinalBoss.avatar.hit(size)
  if size ~= 'weak' then return 0 end
  -- Hit first, then laugh: a soft flinch now, the laugh WEAK_LAUGH_DELAY later (only if this very
  -- avatar is still on the table and the fight is still going).
  local V = FinalBoss.avatar
  local o = V.anchor()
  if not o then return 0 end -- no avatar to laugh: the line must not wait for nothing
  enc.laughed_hand = hand -- Last Laugh: winning with the very next hand earns it
  G.E_MANAGER:add_event(Event({trigger = 'after', delay = Dir.WEAK_LAUGH_DELAY, timer = 'REAL',
    blocking = false, blockable = false, func = function()
      FinalBoss.util.guard('weak_laugh', function()
        local e = current()
        if V.anchor() ~= o or not e or e ~= enc or e.ended then return end
        V.laugh(FinalBoss.registry.get(enc.key).voice.pitch)
      end)
      return true
    end}))
  return Dir.WEAK_LAUGH_DELAY + V.LAUGH_DURATION
end

function Dir.on_blind_disabled()
  local enc, blind = current()
  -- 1.2: Chicot disables the boss before its intro, so a Chicot counter jab is its disabled line.
  Dir.fire('disabled', enc and FinalBoss.observe.disabled_jab(enc, blind) or nil)
end

function Dir.on_blind_defeated()
  FinalBoss.curse.clear() -- the curse marks go with the blind (any tier)
  Dir.flush_pending() -- (the twist clean-up runs ungated in hooks.lua's mod.calculate)
  local raw = FinalBoss.util.state().encounter
  local gb = G.GAME.blind
  -- 1.3.1: the winning hand's score was unknown, so on_hand_after could not call it a win: it takes
  -- the win data now (win_start stays nil) and the boss says its defeat line (forced; a nemesis its
  -- own), unless a defeat line already played this blind.
  if raw and gb and gb.config.blind and gb.config.blind.key == raw.key and FinalBoss.logic.late_win(raw)
      and not (raw.fired and raw.fired.defeat) then
    Dir.fire('defeat', {force = true, line = FinalBoss.memory.defeat_line(raw, 'defeat')})
  end
  -- 1.1 memory: the win, for any boss encounter (also below the dialogue ante, tier 'none').
  if raw and raw.boss and not raw.recorded and gb and gb.config.blind and gb.config.blind.key == raw.key then
    -- A disabled blind stays disabled until the next one is set (Blind:defeat keeps the flag), so a
    -- boss disabled at any point of the fight (Chicot, Luchador) is still disabled here.
    raw.powerless = FinalBoss.phases.powerless(raw, gb) or nil
    local m, beaten = FinalBoss.memory.on_win(raw)
    if m then raw.recorded = true end
    -- The nemesis fell (its own defeat line already played): burst, banner; it is now broken.
    if beaten and FinalBoss.config.memory then FinalBoss.memory.celebrate() end
    if m then -- profile achievements (win_* and laughed_hand: Dir.on_hand_after, Dir.stage_hit;
      -- hard_poked and grab_hand: poke.lua)
      FinalBoss.achievements.award_from('defeat', FinalBoss.logic.defeat_achievements, {showdown = raw.showdown,
        start = raw.win_start, hands_left = raw.win_hands_left, hand = raw.win_hand,
        laughed_hand = raw.laughed_hand, nemesis = beaten and not raw.fake_nemesis, -- F9 earns nothing
        final_defeated = m.final_defeated, final_defeated_twisted = m.final_defeated_twisted,
        hard_poked_showdown = raw.hard_poked, grab_hand = raw.grab_hand})
    end
  end
  FinalBoss.memory.unpresent()
  local enc, blind = current()
  if not enc then return end
  enc.ended = true
  -- 1.3: a crushing win with no finale gets the HUD chip's tiered death (light and full tiers); it
  -- replaces the defeat effect.
  local chip = false
  if not enc.finale then
    local ok, res = FinalBoss.util.guard('chip_death', Dir.chip_death, enc, blind)
    chip = ok and res or false
  end
  if not chip then FinalBoss.avatar.set_hud_tremble(false) end -- (a chip death stops it as it shatters)
  if enc.tier ~= 'full' then return end
  if enc.cinematic then
    -- The finale (started on the winning hand) owns the explosion; clean up if it never ran.
    if not enc.finale then
      if not chip then FinalBoss.fx.play(FinalBoss.registry.get(enc.key).fx.defeat, blind) end
      FinalBoss.hpbar.remove()
      FinalBoss.avatar.remove()
    end
  elseif not chip then
    FinalBoss.fx.play(FinalBoss.registry.get(enc.key).fx.defeat, blind)
  end
  FinalBoss.fx.stop()
  FinalBoss.arena.stop()
end

--- The HUD chip's tiered death (1.3) for the blind just defeated (Dir.death_tier): 2x a short slow
--- motion while the chip cracks, then it shatters; 10x a longer slow motion and a screen flash, then
--- it explodes into pieces with a screen shake; 100x the longest freeze, the boss's last words as it
--- starts (said with screen effects off too, never by a nemesis: its own defeat line just played),
--- then the biggest blast about 1.4 s in, after the line could be read (deaths.chip). Reduced motion:
--- no slow motion, no pieces, flashes only. Needs screen effects. Visual only and never blocking
--- (vanilla's defeat and cash-out go on; cinematic.slow_motion's time comes back by itself, and
--- C.reset / C.game_over restore it at once). Returns true when the visuals play.
function Dir.chip_death(enc, blind)
  local L = FinalBoss.logic
  local total, required = fight_numbers(blind)
  local tier = Dir.death_tier(enc, total, required)
  if L.last_words_due(tier, FinalBoss.memory.defeat_line(enc, 'defeat') ~= nil) then
    FinalBoss.util.guard('last_words', Dir.last_words, enc)
  end
  if not (tier and FinalBoss.config.fx and blind.T) then return false end
  local calm = G.SETTINGS.reduced_motion
  local src = {x = blind.T.x, y = blind.T.y, w = blind.T.w, h = blind.T.h}
  local slow = L.slowmo(tier, calm)
  if slow then FinalBoss.cinematic.slow_motion(slow.duration, slow.scale) end
  if slow and slow.flash then FinalBoss.fx.play('flash', blind, '') end
  if not calm then -- the cracks show through the slow motion
    FinalBoss.effects.crack(src, {T = src}, {bare = true})
    blind:juice_up(0.3, 0.2)
    if tier >= 3 then play_sound('explosion_buildup1', 0.8, 0.6) end
  end
  G.E_MANAGER:add_event(Event({trigger = 'after', delay = L.death_boom(tier, calm), timer = 'REAL',
    blocking = false, blockable = false, func = function()
      -- quit or a new run within the wait: the blind is stale, play nothing
      if (G.GAME and G.GAME.FinalBoss and G.GAME.FinalBoss.encounter) ~= enc then return true end
      FinalBoss.util.guard('chip_death', function()
        FinalBoss.avatar.set_hud_tremble(false)
        FinalBoss.deaths.chip(blind, src, tier, calm)
      end)
      return true
    end}))
  return true
end

--- The player pressed Play while the boss's intro (cinematic beats or intro lines) is still
--- running: the speech stops at once, the boss snaps (red flash + shake) and says its interrupted
--- line, which replaces this hand's moment line (react). Once per encounter; discards and
--- key / click skips never get here (only G.STATES.HAND_PLAYED counts).
function Dir.check_interrupt()
  if not (G.STATES and G.STATE == G.STATES.HAND_PLAYED) then return end
  local enc, blind = current()
  if not enc then return end
  local C, D = FinalBoss.cinematic, FinalBoss.dialogue
  local cine, talk = C.active(), D.intro_active()
  if not FinalBoss.logic.should_interrupt{hand_played = true, cinematic_intro = cine,
      dialogue_intro = talk, tier = enc.tier, ended = enc.ended, fired = enc.fired} then return end
  enc.fired.interrupted = true
  local mem = FinalBoss.memory.on_interrupt(enc.key) -- recorded before any visual work can fail
  if mem then
    FinalBoss.achievements.award_from('interrupt', FinalBoss.logic.interrupt_achievements, mem.interrupted)
  end
  enc.interrupt_hand = G.GAME.current_round.hands_played -- this hand's id at context.after
  if cine then C.interrupt() end
  D.end_intro() -- remaining lines dropped; its on_end (letterbox retract, start move) runs once
  -- An interrupted cinematic drops its on_done, so Dir.play_intro never runs: the start move must
  -- still play (moves.start runs once per encounter; a repeat call is a no-op).
  FinalBoss.util.guard('start_move', FinalBoss.moves.start, enc.key)
  FinalBoss.avatar.anger(blind)
  Dir.fire('interrupted', {force = true})
end

--- Per-frame tick (hooks: Game:update wrap). Cheap when nothing is on stage or pending.
function Dir.tick(dt)
  local A, V, H = FinalBoss.arena, FinalBoss.avatar, FinalBoss.hpbar
  FinalBoss.cinematic.tick() -- 1.3: slow motion ends on time
  if FinalBoss.cinematic.active() or FinalBoss.dialogue.intro_active() then Dir.check_interrupt() end
  FinalBoss.observe.idle_tick() -- 1.2 idle taunts (a few field reads per frame)
  FinalBoss.observe.fear_tick() -- 1.3 the live fear scale (a few field reads while a hand scores)
  FinalBoss.poke.tick() -- 1.2 poke and grab the boss chip
  FinalBoss.dialogue.tick() -- the bubble stays inside the window
  if not (Dir.pending or A.active() or V.exists() or H.exists()) then return end
  if Dir.pending then check_pending() end
  V.tick(dt)
  H.tick(dt)
  A.tick(dt)
end

--- Remove every stage element and restore time, background and vignette (run teardown or a
--- guard failure). Each step is isolated so one failure cannot skip the others.
local resetting = false -- re-entrancy guard: a failing step must not recurse via util.guard

function Dir.reset_stage()
  Dir.pending = nil -- dropped, never run
  FinalBoss.observe.arrival = nil
  FinalBoss.observe.play_mark = nil
  if resetting then return end
  resetting = true
  local ok, err = pcall(function()
    for _, step in ipairs({FinalBoss.cinematic.reset, FinalBoss.hpbar.remove, FinalBoss.avatar.remove,
        FinalBoss.arena.reset, FinalBoss.fx.reset, FinalBoss.effects.reset, FinalBoss.moves.reset,
        FinalBoss.phases.reset, FinalBoss.phases.clear_twists, FinalBoss.music.unduck,
        FinalBoss.memory.unpresent, FinalBoss.poke.reset, FinalBoss.hype.remove,
        function() FinalBoss.avatar.set_hud_tremble(false) end}) do
      local sok, serr = pcall(step)
      if not sok then FinalBoss.util.log('error', 'reset_stage step failed: ' .. tostring(serr)) end
    end
  end)
  resetting = false
  if not ok then FinalBoss.util.log('error', 'reset_stage failed: ' .. tostring(err)) end
end

return Dir
