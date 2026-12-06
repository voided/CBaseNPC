#include <sourcemod>
#include <sdktools>
#include <cbasenpc>

#pragma newdecls required
#pragma semicolon 1

#define PREFIX "[NextBot contract]"
#define CLASSNAME "cbasenpc_contract_npc"
#define MODEL "models/player/scout.mdl"

public Plugin myinfo =
{
	name = "CBaseNPC NextBot SDK contracts",
	description = "Manual functional tests of action hierarchy, goals, and locomotion",
	version = "1.0"
};

CEntityFactory g_Factory;
NextBotActionFactory g_Root, g_Child, g_Interrupt, g_Replacement;
NextBotAction g_RootAction, g_ChildAction, g_InterruptAction;
int g_Entity = INVALID_ENT_REFERENCE;
int g_Pass, g_Fail, g_Skip, g_Runs;
bool g_Running, g_Replace, g_Move, g_VerifyEnd, g_BlockMovement;
char g_Trace[256];
float g_CommandGoal[3], g_Goal[3], g_Start[3];
PathFollower g_Path;
int g_MoveSuccess, g_MoveFailure, g_MoveUpdates;
float g_StartTime;

public void OnPluginStart()
{
	RegServerCmd("cbasenpc_nextbot_contract_run", Run);
}
public void OnMapStart()
{
	PrecacheModel(MODEL, true);
}
public void OnMapEnd()
{
	if (g_Running)
	{
		PrintToServer("%s FAIL interrupted by map change", PREFIX);
		Cleanup();
	}
}

void Check(bool ok, const char[] name)
{
	if (ok) g_Pass++;
	else g_Fail++;
	PrintToServer("%s %s %s", PREFIX, ok ? "PASS" : "FAIL", name);
}

void Skip(const char[] name)
{
	g_Skip++;
	PrintToServer("%s SKIP %s", PREFIX, name);
}

void Trace(const char[] token)
{
	StrCat(g_Trace, sizeof(g_Trace), token);
	StrCat(g_Trace, sizeof(g_Trace), " ");
}

void CheckTrace(const char[] expected, const char[] name)
{
	PrintToServer("%s trace: %s", PREFIX, g_Trace);
	Check(StrEqual(g_Trace, expected), name);
	g_Trace[0] = '\0';
}

void Cleanup()
{
	g_Move = false;
	if (view_as<int>(g_Path) != 0)
	{
		int entity = EntRefToEntIndex(g_Entity);
		if (entity != INVALID_ENT_REFERENCE)
		{
			INextBot bot = CBaseNPC_GetNextBotOfEntity(entity);
			if (bot != NULL_NEXT_BOT)
			{
				bot.NotifyPathDestruction(g_Path);
				Check(view_as<int>(bot.GetCurrentPath()) == 0, "path destruction notification clears current path");
			}
		}
		g_Path.Destroy();
		g_Path = view_as<PathFollower>(0);
	}
	if (g_Factory != null)
	{
		g_Trace[0] = '\0';
		g_Factory.Uninstall();
		if (g_VerifyEnd)
			CheckTrace("replacement-end root-end ", "teardown ends contained action before parent");
		Check(EntRefToEntIndex(g_Entity) == INVALID_ENT_REFERENCE, "factory removes NPC");
		delete g_Factory;
	}
	delete g_Replacement;
	delete g_Interrupt;
	delete g_Child;
	delete g_Root;
	g_Entity = INVALID_ENT_REFERENCE;
	g_Running = false;
}

void Finish()
{
	Cleanup();
	PrintToServer("%s RESULT run=%d pass=%d fail=%d skip=%d", PREFIX, g_Runs, g_Pass, g_Fail, g_Skip);
}

public NextBotAction InitialChild(NextBotAction action, int actor)
{
	Trace("initial-child");
	return g_Child.Create();
}

public int RootStart(NextBotAction action, int actor, NextBotAction prior)
{
	g_RootAction = action;
	Trace("root-start");
	Check(action.Actor == actor && action.ActiveChild == g_ChildAction
		&& action.Parent == NULL_ACTION, "root actor and active child set before OnStart");
	return action.Continue();
}

public int RootUpdate(NextBotAction action, int actor, float interval)
{
	if (!g_Move)
		Trace("root-update");
	else if (g_MoveSuccess == 0 && g_MoveFailure == 0)
	{
		g_MoveUpdates++;
		g_Path.Update(CBaseNPC_GetNextBotOfEntity(actor));
	}
	return action.Continue();
}

public int ChildStart(NextBotAction action, int actor, NextBotAction prior)
{
	g_ChildAction = action;
	Trace("child-start");
	Check(action.Actor == actor && action.Parent != NULL_ACTION
		&& action.Parent.IsNamed("ContractRoot"), "contained action actor and parent");
	return action.Continue();
}

public int ChildUpdate(NextBotAction action, int actor, float interval)
{
	Trace("child-update");
	return action.Continue();
}

public int ChildApproach(NextBotAction action, int actor, const float goal[3], float range)
{
	Trace("child-command");
	Check(actor == EntRefToEntIndex(g_Entity) && GetVectorDistance(goal, g_CommandGoal) < 0.01
		&& FloatAbs(range - 24.0) < 0.01, "approach command payload");
	return action.TrySuspendFor(g_Interrupt.Create(), RESULT_IMPORTANT, "contract approach");
}

public int ChildSuspend(NextBotAction action, int actor, NextBotAction interrupt)
{
	Trace("child-suspend");
	Check(interrupt.IsNamed("ContractInterrupt"), "OnSuspend receives interrupting action");
	return action.Continue();
}

public int InterruptStart(NextBotAction action, int actor, NextBotAction prior)
{
	g_InterruptAction = action;
	Trace("interrupt-start");
	Check(prior == g_ChildAction && action.ActionBuriedUnderMe == prior
		&& prior.ActionCoveringMe == action && action.Parent == g_RootAction,
		"interrupt stack backlinks and containing parent");
	return action.Continue();
}

public int InterruptUpdate(NextBotAction action, int actor, float interval)
{
	Trace("interrupt-update");
	return action.Done("contract completed");
}

public void InterruptEnd(NextBotAction action, int actor, NextBotAction next)
{
	Trace("interrupt-end");
	Check(next == g_ChildAction, "Done OnEnd receives resumed action");
}

public int ChildResume(NextBotAction action, int actor, NextBotAction interrupt)
{
	Trace("child-resume");
	Check(interrupt == g_InterruptAction && action.ActionCoveringMe == NULL_ACTION
		&& g_RootAction.ActiveChild == action, "OnResume restores child and clears covering action");
	return action.Continue();
}

public int ChildCommand(NextBotAction action, int actor, const char[] command)
{
	Trace("child-string");
	Check(StrEqual(command, "contract replace"), "command string callback");
	g_Replace = true;
	return action.TryContinue();
}

public int ChildTickReplace(NextBotAction action, int actor, float interval)
{
	if (g_Replace)
	{
		Trace("child-change");
		return action.ChangeTo(g_Replacement.Create(), "contract replacement");
	}
	return ChildUpdate(action, actor, interval);
}

public void ChildEnd(NextBotAction action, int actor, NextBotAction next)
{
	Trace("child-end");
	Check(next != NULL_ACTION && next.IsNamed("ContractReplacement"), "ChangeTo ends old action with replacement");
}

public int ReplacementStart(NextBotAction action, int actor, NextBotAction prior)
{
	Trace("replacement-start");
	Check(prior == g_ChildAction && action.Parent == g_RootAction
		&& g_RootAction.ActiveChild == action, "ChangeTo maintains parent and updates active child");
	return action.Continue();
}

public int ReplacementUpdate(NextBotAction action, int actor, float interval)
{
	if (!g_Move) Trace("replacement-update");
	return action.Continue();
}

public void RootEnd(NextBotAction action, int actor, NextBotAction next) { Trace("root-end"); }
public void ReplacementEnd(NextBotAction action, int actor, NextBotAction next) { Trace("replacement-end"); }

public int ChildPause(NextBotAction action, int actor, float duration)
{
	Trace("child-pause");
	Check(FloatAbs(duration - 1.5) < 0.01, "pause command duration");
	return action.TryContinue();
}
public int ChildResumeCommand(NextBotAction action, int actor)
{
	Trace("child-resume-command");
	return action.TryContinue();
}
public QueryResultType RootPosition(NextBotAction action, INextBot bot, const float pos[3])
{
	if (g_Move)
		return g_BlockMovement ? ANSWER_NO : ANSWER_YES;
	return pos[0] > 0.0 ? ANSWER_YES : ANSWER_NO;
}
public void RootTargetPoint(NextBotAction action, INextBot bot, int subject, float pos[3])
{
	Check(subject == EntRefToEntIndex(g_Entity), "target point query subject");
	pos[0] = 10.0; pos[1] = 20.0; pos[2] = 30.0;
}
public QueryResultType RootHurry(NextBotAction action, INextBot bot) { return ANSWER_YES; }
public QueryResultType ChildHurry(NextBotAction action, INextBot bot) { return ANSWER_NO; }
public QueryResultType InterruptHurry(NextBotAction action, INextBot bot) { return ANSWER_UNDEFINED; }
public QueryResultType RootRetreat(NextBotAction action, INextBot bot) { return ANSWER_YES; }
public QueryResultType InterruptRetreat(NextBotAction action, INextBot bot) { return ANSWER_NO; }

public int MoveSuccess(NextBotAction action, int actor, Path path)
{
	if (!g_Move)
		return action.TryContinue();
	g_MoveSuccess++;
	Check(path == view_as<Path>(g_Path) && actor == EntRefToEntIndex(g_Entity), "OnMoveToSuccess path and actor");
	return action.TryContinue();
}
public int MoveFailure(NextBotAction action, int actor, Path path, MoveToFailureType reason)
{
	if (!g_Move)
		return action.TryContinue();
	g_MoveFailure++;
	PrintToServer("%s movement failure reason=%d", PREFIX, reason);
	return action.TryContinue();
}

void MakeFactories()
{
	g_Root = new NextBotActionFactory("ContractRoot");
	g_Child = new NextBotActionFactory("ContractChild");
	g_Interrupt = new NextBotActionFactory("ContractInterrupt");
	g_Replacement = new NextBotActionFactory("ContractReplacement");
	g_Root.SetCallback(NextBotActionCallbackType_InitialContainedAction, InitialChild);
	g_Root.SetCallback(NextBotActionCallbackType_OnStart, RootStart);
	g_Root.SetCallback(NextBotActionCallbackType_Update, RootUpdate);
	g_Root.SetCallback(NextBotActionCallbackType_OnEnd, RootEnd);
	g_Root.SetQueryCallback(ContextualQueryType_IsPositionAllowed, RootPosition);
	g_Root.SetQueryCallback(ContextualQueryType_SelectTargetPoint, RootTargetPoint);
	g_Root.SetQueryCallback(ContextualQueryType_ShouldHurry, RootHurry);
	g_Root.SetQueryCallback(ContextualQueryType_ShouldRetreat, RootRetreat);
	g_Root.SetEventCallback(EventResponderType_OnMoveToSuccess, MoveSuccess);
	g_Root.SetEventCallback(EventResponderType_OnMoveToFailure, MoveFailure);
	g_Child.SetCallback(NextBotActionCallbackType_OnStart, ChildStart);
	g_Child.SetCallback(NextBotActionCallbackType_Update, ChildTickReplace);
	g_Child.SetCallback(NextBotActionCallbackType_OnSuspend, ChildSuspend);
	g_Child.SetCallback(NextBotActionCallbackType_OnResume, ChildResume);
	g_Child.SetCallback(NextBotActionCallbackType_OnEnd, ChildEnd);
	g_Child.SetEventCallback(EventResponderType_OnCommandApproach, ChildApproach);
	g_Child.SetEventCallback(EventResponderType_OnCommandString, ChildCommand);
	g_Child.SetEventCallback(EventResponderType_OnCommandPause, ChildPause);
	g_Child.SetEventCallback(EventResponderType_OnCommandResume, ChildResumeCommand);
	g_Child.SetQueryCallback(ContextualQueryType_ShouldHurry, ChildHurry);
	g_Interrupt.SetCallback(NextBotActionCallbackType_OnStart, InterruptStart);
	g_Interrupt.SetCallback(NextBotActionCallbackType_Update, InterruptUpdate);
	g_Interrupt.SetCallback(NextBotActionCallbackType_OnEnd, InterruptEnd);
	g_Interrupt.SetQueryCallback(ContextualQueryType_ShouldHurry, InterruptHurry);
	g_Interrupt.SetQueryCallback(ContextualQueryType_ShouldRetreat, InterruptRetreat);
	g_Replacement.SetCallback(NextBotActionCallbackType_OnStart, ReplacementStart);
	g_Replacement.SetCallback(NextBotActionCallbackType_Update, ReplacementUpdate);
	g_Replacement.SetCallback(NextBotActionCallbackType_OnEnd, ReplacementEnd);
}

public Action Run(int args)
{
	if (g_Running)
		return Plugin_Handled;

	g_Running = true;
	g_Runs++;
	g_Pass = g_Fail = g_Skip = g_MoveSuccess = g_MoveFailure = g_MoveUpdates = 0;
	g_Replace = g_Move = g_VerifyEnd = g_BlockMovement = false;
	g_Trace[0] = '\0';
	MakeFactories();
	g_Factory = new CEntityFactory(CLASSNAME);
	g_Factory.DeriveFromNPC();
	g_Factory.SetInitialActionFactory(g_Root);
	g_Factory.Install();
	int entity = CreateEntityByName(CLASSNAME);
	Check(entity != -1, "create contract NPC");
	if (entity == -1)
	{
		Finish();
		return Plugin_Handled;
	}
	g_Entity = EntIndexToEntRef(entity);
	DispatchKeyValue(entity, "model", MODEL);
	DispatchSpawn(entity);
	CBaseEntity(entity).SetModel(MODEL);
	CBaseNPC npc = TheNPCs.FindNPCByEntIndex(entity);
	INextBot bot = npc.GetBot();
	IIntention intention = npc.GetIntention();

	// Valve NextBotBehavior.h: InvokeOnStart starts the child first;
	// InvokeUpdate updates the child before the containing action.
	intention.Update();
	CheckTrace("initial-child child-start root-start ", "contained child starts before parent");
	intention.Update();
	CheckTrace("child-update root-update ", "contained child updates before parent");
	Check(intention.ShouldHurry() == ANSWER_NO, "child query takes precedence over parent");
	Check(intention.ShouldRetreat() == ANSWER_YES, "undefined child query falls back to parent");
	float allowed[3] = {12.0, 0.0, 0.0}, denied[3] = {-12.0, 0.0, 0.0}, selected[3];
	Check(intention.IsPositionAllowed(allowed) == ANSWER_YES && intention.IsPositionAllowed(denied) == ANSWER_NO,
		"position query callback uses coordinates and returns yes/no");
	intention.SelectTargetPoint(entity, selected);
	float expectedPoint[3] = {10.0, 20.0, 30.0};
	Check(GetVectorDistance(selected, expectedPoint) < 0.01, "target point query writes vector from parent");
	bot.OnCommandPause(1.5);
	bot.OnCommandResume();
	CheckTrace("child-pause child-resume-command ", "pause and resume commands reach active child");
	intention.Update();
	CheckTrace("child-update root-update ", "TryContinue leaves behavior running");

	// Event result is queued and applied on the next behavior update.
	g_CommandGoal[0] = 123.0; g_CommandGoal[1] = 456.0; g_CommandGoal[2] = 78.0;
	bot.OnCommandApproach(g_CommandGoal, 24.0);
	CheckTrace("child-command ", "approach event deferred until behavior update");
	intention.Update();
	CheckTrace("child-suspend interrupt-start root-update ", "event suspension order");
	Check(intention.ShouldHurry() == ANSWER_NO, "undefined interrupt query falls back to buried action");
	Check(intention.ShouldRetreat() == ANSWER_NO, "active interrupt query precedes parent");
	intention.Update();
	CheckTrace("interrupt-update interrupt-end child-resume root-update ", "Done resumes suspended action in order");
	Check(intention.ShouldRetreat() == ANSWER_YES, "resumed hierarchy restores query response");
	bot.OnCommandString("contract replace");
	CheckTrace("child-string ", "command reaches resumed child");
	intention.Update();
	CheckTrace("child-change child-end replacement-start root-update ", "ChangeTo transition order");
	intention.Update();
	CheckTrace("replacement-update root-update ", "replacement updates before parent");
	Check(intention.ShouldHurry() == ANSWER_YES, "replacement undefined query falls back to parent");
	g_VerifyEnd = true;

	// Valve NextBotGroundLocomotion.cpp: Run/Walk/Stop set desired speed.
	CBaseNPC_Locomotion loco = npc.GetLocomotion();
	npc.flRunSpeed = 220.0;
	npc.flWalkSpeed = 90.0;
	// The base_npc default jump height is zero. Give this ordinary mobile
	// NPC a usable step/jump capability, including normal nav/floor offsets.
	npc.flJumpHeight = 45.0;
	float mins[3] = {-20.0, -20.0, 0.0}, maxs[3] = {20.0, 20.0, 80.0};
	npc.SetBodyMins(mins);
	npc.SetBodyMaxs(maxs);
	loco.Run();
	Check(FloatAbs(loco.GetDesiredSpeed() - 220.0) < 0.01, "Run selects configured run speed");
	loco.Walk();
	Check(FloatAbs(loco.GetDesiredSpeed() - 90.0) < 0.01, "Walk selects configured walk speed");
	loco.Stop();
	Check(FloatAbs(loco.GetDesiredSpeed()) < 0.01, "Stop sets zero desired speed");
	// SDK ILocomotion::SetSpeedLimit is a no-op; GroundLocomotion
	// computes GetSpeedLimit from actual posture (not the setter).
	float priorLimit = loco.GetSpeedLimit();
	loco.SetSpeedLimit(180.0);
	Check(priorLimit > 0.0 && loco.GetSpeedLimit() == priorLimit, "SDK ground locomotion speed limit is posture-derived");

	if (!PreparePath(entity, bot))
	{
		Finish();
		return Plugin_Handled;
	}
	TestChaseGoal(bot);
	g_Move = true;
	g_BlockMovement = true;
	g_StartTime = GetGameTime();
	CreateTimer(0.25, CheckMovement, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
	return Plugin_Handled;
}

bool PreparePath(int entity, INextBot bot)
{
	// Pick a flat, wide, unblocked nav area for a local path fixture.
	CNavArea area = NULL_AREA;
	if (TheNavMesh.IsLoaded())
	{
		for (int i = 0; i < TheNavAreas.Count; i++)
		{
			CNavArea candidate = TheNavAreas.Get(i);
			if (candidate == NULL_AREA || candidate.IsBlocked(TEAM_ANY)
				|| candidate.GetSizeX() < 140.0 || candidate.GetSizeY() < 100.0)
				continue;
			float center[3], start[3], goal[3];
			candidate.GetCenter(center);
			start = center; goal = center;
			start[0] -= 40.0; goal[0] += 40.0;
			if (FloatAbs(candidate.GetZ(start[0], start[1]) - candidate.GetZ(goal[0], goal[1])) > 2.0)
				continue;
			start[2] = candidate.GetZ(start[0], start[1]) + 5.0;
			goal[2] = candidate.GetZ(goal[0], goal[1]);
			float end[3]; end = goal; end[2] += 5.0;
			float mins[3] = {-20.0, -20.0, 0.0}, maxs[3] = {20.0, 20.0, 80.0};
			Handle trace = TR_TraceHullFilterEx(start, end, mins, maxs, MASK_PLAYERSOLID, IgnoreNpc, entity);
			bool clear = !TR_DidHit(trace);
			delete trace;
			if (!clear || !HasFlatGround(start, entity) || !HasFlatGround(end, entity))
				continue;
			area = candidate;
			g_Start = start; g_Goal = goal;
			break;
		}
	}
	if (area == NULL_AREA)
	{
		Skip("no clear flat nav fixture for movement");
		return false;
	}

	PrintToServer("%s movement fixture area=%d from %.1f %.1f %.1f to %.1f %.1f %.1f", PREFIX,
		area.GetID(), g_Start[0], g_Start[1], g_Start[2], g_Goal[0], g_Goal[1], g_Goal[2]);
	CBaseEntity(entity).Teleport(g_Start);
	CBaseCombatCharacter(entity).UpdateLastKnownArea();
	Check(CBaseCombatCharacter(entity).GetLastKnownArea() == area, "movement fixture nav area");
	g_Path = PathFollower(_, Path_FilterIgnoreActors, Path_FilterOnlyActors);
	bool built = g_Path.ComputeToPos(bot, g_Goal);
	Check(built && g_Path.IsValid(), "local route to explicit movement goal");
	if (!built || !g_Path.IsValid())
		return false;

	// Valve Path::BuildTrivialPath and PathFollower::OnPathChanged.
	Segment first = g_Path.FirstSegment(), last = g_Path.LastSegment();
	Check(first != NULL_PATH_SEGMENT && last != NULL_PATH_SEGMENT && g_Path.NextSegment(first) == last
		&& g_Path.PriorSegment(last) == first && g_Path.NextSegment(last) == NULL_PATH_SEGMENT,
		"same-area path contains precisely start and goal segments");
	Check(g_Path.GetCurrentGoal() == first, "new follower starts at first segment");
	float endpoint[3];
	g_Path.GetEndPosition(endpoint);
	Check(GetVectorDistance(endpoint, g_Goal) < 0.1, "path end equals requested goal");
	float len = g_Path.GetLength();
	Check(FloatAbs(len - 80.0) < 1.0, "flat trivial path length equals distance");
	g_Path.MoveCursorToStart();
	Check(FloatAbs(g_Path.GetCursorPosition()) < 0.01, "cursor start");
	g_Path.MoveCursor(len * 0.5, MOVECUR_ABS);
	Check(FloatAbs(g_Path.GetCursorPosition() - len * 0.5) < 0.01, "cursor absolute movement");
	g_Path.MoveCursor(len, MOVECUR_REL);
	Check(FloatAbs(g_Path.GetCursorPosition() - len) < 0.01, "cursor clamps at end");
	g_Path.MoveCursorToStart();
	g_Path.SetMinLookAheadDistance(25.0);
	float distance = GetVectorDistance(g_Start, g_Goal);
	Check(FloatAbs(bot.GetRangeToEx(g_Goal) - distance) < 0.01
		&& FloatAbs(bot.GetRangeSquaredToEx(g_Goal) - distance * distance) < 0.1
		&& bot.IsRangeLessThanEx(g_Goal, 90.0) && bot.IsRangeGreaterThanEx(g_Goal, 70.0), "goal distance and squared range queries");
	return true;
}

// Valve NextBotChasePath.h/.cpp: chase refresh is throttled, a stationary
// subject has no velocity lead, and tolerance is 33% of the subject range.
void TestChaseGoal(INextBot bot)
{
	int marker = CreateEntityByName("info_target");
	Check(marker != -1, "create ordinary chase goal marker");
	if (marker == -1)
		return;
	DispatchSpawn(marker);
	CBaseEntity target = CBaseEntity(marker);
	target.Teleport(g_Goal);
	ChasePath chase = ChasePath(DONT_LEAD_SUBJECT, _, Path_FilterIgnoreActors, Path_FilterOnlyActors);
	Check(FloatAbs(chase.GetLeadRadius() - 500.0) < 0.01
		&& chase.GetMaxPathLength() == 0.0 && chase.GetLifetime() == 0.0, "SDK default chase radius and unlimited length/lifetime");
	float predicted[3], end[3], moved[3];
	chase.PredictSubjectPosition(bot, marker, predicted);
	Check(GetVectorDistance(predicted, g_Goal) < 0.1, "stationary chase subject has no velocity lead");
	chase.Update(bot, marker);
	Check(chase.IsValid(), "chase update computes path to marker");
	if (chase.IsValid())
	{
		chase.GetEndPosition(end);
		Check(GetVectorDistance(end, g_Goal) < 0.1 && !chase.IsRepathNeeded(bot, marker),
			"chase endpoint matches stationary marker; no repath needed");
		// SDK path endpoints are projected to the nav surface, even on
		// slightly uneven areas. Keep the moving marker on that surface.
		CNavArea area = CBaseCombatCharacter(bot.GetEntity()).GetLastKnownArea();
		moved = g_Goal;
		moved[0] -= 5.0;
		moved[2] = area.GetZ(moved[0], moved[1]);
		target.Teleport(moved);
		Check(!chase.IsRepathNeeded(bot, marker), "small marker movement below repath threshold");
		moved[0] -= 30.0;
		moved[2] = area.GetZ(moved[0], moved[1]);
		target.Teleport(moved);
		Check(chase.IsRepathNeeded(bot, marker), "larger marker movement exceeds repath threshold");
		chase.Update(bot, marker);
		chase.GetEndPosition(end);
		Check(GetVectorDistance(end, g_Goal) < 0.1, "chase refresh throttles immediate repath");
		chase.Invalidate();
		chase.Update(bot, marker);
		if (chase.IsValid())
			chase.GetEndPosition(end);
		PrintToServer("%s repath valid=%d endpoint delta=%.3f", PREFIX, chase.IsValid(), GetVectorDistance(end, moved));
		Check(chase.IsValid() && GetVectorDistance(end, moved) < 0.1,
			"invalidated chase refreshes to moved marker");
	}
	bot.NotifyPathDestruction(chase);
	chase.Destroy();
	RemoveEntity(marker);
}

bool HasFlatGround(const float pos[3], int entity)
{
	float bottom[3], normal[3], hit[3];
	bottom = pos;
	bottom[2] -= 20.0;
	Handle trace = TR_TraceRayFilterEx(pos, bottom, MASK_PLAYERSOLID, RayType_EndPoint, IgnoreNpc, entity);
	bool grounded = TR_DidHit(trace) && !TR_StartSolid(trace);
	if (grounded)
	{
		TR_GetPlaneNormal(trace, normal);
		TR_GetEndPosition(hit, trace);
		grounded = normal[2] >= 0.98 && FloatAbs(hit[2] - (pos[2] - 5.0)) < 4.0;
	}
	delete trace;
	return grounded;
}

public bool IgnoreNpc(int entity, int mask, any data)
{
	return entity != data;
}

public Action CheckMovement(Handle timer)
{
	if (!g_Running)
		return Plugin_Stop;
	int entity = EntRefToEntIndex(g_Entity);
	if (entity == INVALID_ENT_REFERENCE)
	{
		Check(false, "NPC survived movement test");
		Finish();
		return Plugin_Stop;
	}
	INextBot bot = CBaseNPC_GetNextBotOfEntity(entity);
	float pos[3]; bot.GetPosition(pos);
	// The SDK's ground locomotion UpdatePosition honors IsPositionAllowed.
	// First let normal movement attempt to advance while the query vetoes it.
	if (g_BlockMovement && (GetGameTime() - g_StartTime >= 0.5 || g_MoveSuccess || g_MoveFailure))
	{
		if (g_MoveUpdates)
		{
			float horizontal[3]; horizontal = pos; horizontal[2] = g_Start[2];
			Check(GetVectorDistance(horizontal, g_Start) < 5.0 && g_MoveSuccess == 0 && g_MoveFailure == 0,
				"position query veto prevents physical goal movement");
		}
		else
			Skip("position veto requires automatic locomotion updates");
		g_BlockMovement = false;
		g_StartTime = GetGameTime();
		return Plugin_Continue;
	}
	if (g_MoveSuccess || g_MoveFailure || GetGameTime() - g_StartTime > 6.0)
	{
		PrintToServer("%s movement updates=%d success=%d failure=%d goal_dist=%.2f pos=%.1f %.1f %.1f", PREFIX,
			g_MoveUpdates, g_MoveSuccess, g_MoveFailure, GetVectorDistance(pos, g_Goal), pos[0], pos[1], pos[2]);
		if (!g_MoveUpdates)
			Skip("automatic path updates unavailable on idle server; repeat in active round");
		else
		{
			Check(bot.GetCurrentPath() == g_Path, "PathFollower.Update registers current path");
			Check(g_MoveFailure == 0, "no path movement failure event");
			Check(g_MoveSuccess == 1, "natural movement produces exactly one goal reached event");
			if (g_MoveSuccess || g_MoveFailure)
				Check(!g_Path.IsValid() && g_Path.GetCurrentGoal() == NULL_PATH_SEGMENT,
					"finished follower invalidates path when callback does not recompute");
			Check(GetVectorDistance(pos, g_Goal) < 35.0, "physical NPC moves into goal tolerance");
		}
		Finish();
		return Plugin_Stop;
	}
	return Plugin_Continue;
}
