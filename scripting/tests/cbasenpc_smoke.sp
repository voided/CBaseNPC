#include <sourcemod>
#include <sdktools>
#include <cbasenpc>

#pragma newdecls required
#pragma semicolon 1

public Plugin myinfo =
{
	name = "CBaseNPC smoke test",
	description = "Checks a basic entity factory and SourcePawn Address ABI",
	version = "1.0"
};

public void OnPluginStart()
{
	RegServerCmd("cbasenpc_smoke", RunSmokeTest);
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
