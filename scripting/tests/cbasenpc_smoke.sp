#include <sourcemod>
#include <sdktools>
#include <cbasenpc>

#pragma newdecls required
#pragma semicolon 1

public Plugin myinfo =
{
	name = "CBaseNPC smoke test",
	description = "Checks entity factories, shared NPC datamaps and the SourcePawn Address ABI",
	version = "1.0"
};

public void OnPluginStart()
{
	RegServerCmd("cbasenpc_smoke", RunSmokeTest);
	RegServerCmd("cbasenpc_smoke_shared_datamap", RunSharedDataMapSmokeTest);
}

public Action RunSmokeTest(int args)
{
	CEntityFactory factory = new CEntityFactory("cbasenpc_smoke_target");
	factory.DeriveFromClass("info_target");
	factory.BeginDataMapDesc().DefineIntField("m_smokeValue").EndDataMapDesc();
	factory.Install();

	int entity = CreateEntityByName("cbasenpc_smoke_target");
	bool passed = entity != -1;
	if (passed)
	{
		passed = CEntityFactory.GetFactoryOfEntity(entity) == factory;
		SetEntProp(entity, Prop_Data, "m_smokeValue", 42);
		passed = passed && GetEntProp(entity, Prop_Data, "m_smokeValue") == 42;
		passed = passed && CBaseEntity(entity).NetworkProp() != Address_Null;
		passed = passed && CBaseEntity(entity).CollisionProp() != Address_Null;
	}

	// The factory owns the entity and removes it on uninstall.
	int ref = passed ? EntIndexToEntRef(entity) : INVALID_ENT_REFERENCE;
	factory.Uninstall();
	delete factory;

	if (!passed)
		SetFailState("[CBaseNPC smoke] FAIL: entity factory or address check");
	else
		RequestFrame(CheckCleanup, ref);

	return Plugin_Handled;
}

void CheckCleanup(int ref)
{
	if (EntRefToEntIndex(ref) == INVALID_ENT_REFERENCE)
		PrintToServer("[CBaseNPC smoke] PASS");
	else
		SetFailState("[CBaseNPC smoke] FAIL: entity not removed");
}


public Action RunSharedDataMapSmokeTest(int args)
{
	CEntityFactory factory = new CEntityFactory("cbasenpc_smoke_npc");
	factory.DeriveFromNPC();
	factory.BeginDataMapDesc().DefineIntField("m_smokeValue").EndDataMapDesc();
	factory.Install();

	int raw = CreateEntityByName("base_npc");
	int custom = CreateEntityByName("cbasenpc_smoke_npc");
	bool passed = raw != -1 && custom != -1;

	if (passed)
	{
		// The shared hook must preserve native fields on both receivers, but
		// expose the custom datamap only on entities owned by this factory.
		passed = HasEntProp(raw, Prop_Data, "m_iHealth")
			&& HasEntProp(custom, Prop_Data, "m_iHealth")
			&& !HasEntProp(raw, Prop_Data, "m_smokeValue")
			&& HasEntProp(custom, Prop_Data, "m_smokeValue")
			&& CEntityFactory.GetFactoryOfEntity(custom) == factory;

		if (passed)
		{
			SetEntProp(custom, Prop_Data, "m_smokeValue", 42);
			passed = GetEntProp(custom, Prop_Data, "m_smokeValue") == 42;
		}
	}

	int customRef = custom == -1 ? INVALID_ENT_REFERENCE : EntIndexToEntRef(custom);
	factory.Uninstall();
	delete factory;

	if (raw != -1)
	{
		passed = passed && HasEntProp(raw, Prop_Data, "m_iHealth")
			&& !HasEntProp(raw, Prop_Data, "m_smokeValue");
		RemoveEntity(raw);
	}

	if (!passed)
		SetFailState("[CBaseNPC shared datamap smoke] FAIL: native or custom datamap check");
	else
		RequestFrame(CheckSharedDataMapCleanup, customRef);

	return Plugin_Handled;
}

void CheckSharedDataMapCleanup(int ref)
{
	if (EntRefToEntIndex(ref) == INVALID_ENT_REFERENCE)
		PrintToServer("[CBaseNPC shared datamap smoke] PASS");
	else
		SetFailState("[CBaseNPC shared datamap smoke] FAIL: custom entity not removed");
}
