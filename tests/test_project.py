import sys, tempfile, unittest, os, shutil, re
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
(ROOT / ".local").mkdir(exist_ok=True)
sys.path[:0] = [str(ROOT), str(ROOT / ".local/python")]
import launcher as l
from lupa.lua54 import LuaRuntime


def make_save(name, content=b"a"):
    name.parent.mkdir(parents=True, exist_ok=True)
    name.write_bytes(b"\xc1\x83\x2a\x9e" + content * 512)
    return name


class Installation(unittest.TestCase):
    def test_epic_setup_rejects_mismatched_download_or_existing_file(self):
        import epic_sdk
        import io
        folder = self.root / "Epic"
        with patch("urllib.request.urlopen", return_value=io.BytesIO(b"wrong")):
            with self.assertRaisesRegex(ValueError, "verification failed"):
                epic_sdk.install_runtime(folder)
        self.assertEqual(list(folder.iterdir()), [])
        license_file = folder / "license.txt"
        license_file.write_bytes(b"existing")
        with self.assertRaisesRegex(ValueError, "left untouched"):
            epic_sdk.install_runtime(folder)
        self.assertEqual(license_file.read_bytes(), b"existing")

    def test_loader_locks(self):
        err = PermissionError("locked")
        err.winerror = 32
        dest = self.bin / "ue4ss"
        with patch.object(l.time, "sleep"), patch.object(
            Path, "rename", side_effect=[err, dest]
        ) as move:
            self.assertEqual(l.move_loader(self.root / "stage", dest), dest)
            self.assertEqual(move.call_count, 2)
        with patch.object(l.time, "sleep"), patch.object(
            Path, "rename", side_effect=err
        ) as move:
            with self.assertRaises(PermissionError):
                l.move_loader(self.root / "stage", dest)
            self.assertEqual(move.call_count, 6)
            dest.mkdir()
            with self.assertRaises(PermissionError):
                l.move_loader(self.root / "stage", dest)
            self.assertEqual(move.call_count, 7)

    def test_invitations(self):
        code = "c" * 16 + "-" + "a" * 64
        self.assertEqual(
            str(l.invitation("192.168.10.2/" + code, "")[0]), "192.168.10.2"
        )
        self.assertEqual(l.invitation(code, "127.0.0.1")[1], code)
        for bad in [
            "bad",
            "255.255.255.255/" + code,
            "localhost/" + code,
            "224.0.0.2/" + code,
        ]:
            with self.assertRaises(ValueError):
                l.invitation(bad, "127.0.0.1")

    def test_epic_successor_requires_matching_identity_and_transport(self):
        source = make_save(self.root / "migration.sav")
        local_id, other_id = "1" * 32, "2" * 32
        (self.root / "epic.user").write_text(local_id)
        info = self.root / "transition"
        suffix = " 0123456789abcdef " + l.digest(source) + " 0"
        args = self.root, 2, "c" * 16, "d" * 64
        for action, target in [("promote", local_id), ("follow", other_id)]:
            info.write_text(action + " eos-" + target + suffix)
            plan = l.transition(*args, online=True)
            self.assertEqual(plan[:2], (action, target))
            self.assertFalse(plan[-1])
            with self.assertRaises(ValueError):
                l.transition(*args)
        for invalid in [
            "promote eos-" + other_id,
            "follow eos-" + local_id,
            "follow eos-" + "0" * 32,
            "follow 127.0.0.1",
        ]:
            info.write_text(invalid + suffix)
            with self.assertRaises(ValueError):
                l.transition(*args, online=True)

    def test_migration_rejects_modified_save(self):
        path = make_save(self.root / "migration.sav")
        (self.root / "transition").write_text(
            "promote 127.0.0.1 0123456789abcdef " + l.digest(path) + " 1"
        )
        values = self.root, 2, "1" * 16, "a" * 64
        self.assertEqual(l.transition(*values)[0], "promote")
        make_save(path, b"x")
        with self.assertRaises(ValueError):
            l.transition(*values)

    def setUp(self):
        temp = tempfile.TemporaryDirectory(dir=ROOT / ".local")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.bin = self.root / "Game/Binaries/Win64"
        self.bin.mkdir(parents=True)
        self.original = make_save(self.root / "Saved/SaveGames/1234/1234_0.sav")
        self.before = l.digest(self.original)
        ctx = patch.multiple(
            l,
            DATA=self.root,
            PROFILES=self.root / "CaretakerCoop",
            SINGLE=self.root / "Saved",
        )
        ctx.start()
        self.addCleanup(ctx.stop)

    def tearDown(self):
        self.assertEqual(self.before, l.digest(self.original))

    def test_existing(self):
        (self.bin / "dwmapi.dll").write_bytes(b"other")
        with self.assertRaises(RuntimeError):
            l.install(self.bin)
        self.assertEqual((self.bin / "dwmapi.dll").read_bytes(), b"other")

    def test_upgrade_verifies_all_scripts_before_replacing_any(self):
        l.install(self.bin)
        scripts = self.bin / "ue4ss/Mods/CaretakerCoop/Scripts"
        previous = scripts / "quests.lua"
        previous.write_bytes(b"known old version")
        other = scripts / "session.lua"
        original = other.read_bytes()
        other.write_bytes(b"local edit")
        with patch.dict(l.UPGRADES, {"quests.lua": {l.digest(previous)}}):
            with self.assertRaisesRegex(RuntimeError, "Different scripts"):
                l.install(self.bin)
            self.assertEqual(previous.read_bytes(), b"known old version")
            other.write_bytes(original)
            l.install(self.bin)
        self.assertEqual(previous.read_bytes(), (ROOT/"mod/Scripts/quests.lua").read_bytes())
        self.assertEqual(next(l.PROFILES.glob("Backups/upgrade-*/quests.lua")).read_bytes(), b"known old version")

    def test_install_backup_remove(self):
        exe = self.bin / "test.exe"
        exe.write_bytes(b"game")
        l.install(self.bin)
        l.install(self.bin)
        self.assertTrue(l.installed(self.bin))
        self.assertEqual(
            l.digest(next(l.PROFILES.glob("Backups/*/SaveGames/1234/1234_0.sav"))),
            self.before,
        )
        self.assertEqual(
            next(l.PROFILES.glob("Backups/*/Win64/test.exe")).read_bytes(), b"game"
        )
        self.assertTrue(
            (l.remove(self.bin) / "ue4ss/Mods/CaretakerCoop/Scripts/main.lua").exists()
        )
        self.assertEqual(list(self.bin.iterdir()), [exe])

    def test_world_and_handover(self):
        code = "0123456789abcdef"
        folder, io = l.prepare(self.bin, 1, code, self.original)
        world = folder / "Saved/SaveGames/CC_World.sav"
        self.assertEqual(l.digest(world), self.before)
        check = make_save(world.with_name("CC_Checkpoint.sav"), b"b")
        newer = l.digest(check)
        l.prepare(self.bin, 1, code, check)
        self.assertEqual(l.digest(world), newer)
        self.assertEqual(
            l.digest(next(folder.glob("History/*/CC_World.sav"))), self.before
        )
        guest, guestio = l.prepare(self.bin, 2, code)
        self.assertNotEqual(guest, folder)
        migration = make_save(guestio / "migration.sav", b"c")
        (guestio / f"inv_{guest.name}.txt").write_text("inventory")
        for f in guestio.iterdir():
            os.utime(f, (100000, 100000))
        l.persist(guest, guestio)
        migration = guest / "Crew/migration.sav"
        self.assertEqual(l.latest("crew_*_2/Crew/migration.sav"), migration)
        l.prepare(self.bin, 1, code, migration)
        self.assertEqual(l.digest(world), l.digest(migration))
        self.assertEqual((io / "handover.txt").read_text(), "inventory")
        (io / "game.status").write_text("2,4|")
        self.assertIn("seats 1, 2, 4", l.status_text(1, io, folder))
        self.assertIn("Reconnecting", l.status_text(2, guestio, guest))
        with self.assertRaises(ValueError):
            l.prepare(self.bin, 1, "../Voyage", self.original)
        with self.assertRaises(ValueError):
            l.check_save(make_save(self.root / "Account.sav"))


class Gameplay(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime()
        self.lua.globals().scripts = str(ROOT / "mod/Scripts").replace("\\", "/")
        self.lua.execute("""
            package.path=scripts..'/?.lua'
            package.loaded.UEHelpers={}
            function StaticFindObject(path) return nil end
            function RegisterHook() end
            Key={F8=8}
            function RegisterKeyBind() end
            function FindAllOf() return {} end
            function FindFirstOf() return nil end
            function ExecuteInGameThread() end
            function ExecuteInGameThreadWithDelay() end
            function LoopInGameThreadWithDelay() end
            function RegisterBeginPlayPostHook() end
        """)

    def test_stopped_bridge_blocks_automatic_restart(self):
        self.lua.execute("""
            local cmd="-ccProfile=crew_test_2 -ccRole=guest"
            local u=package.loaded.UEHelpers
            u.GetKismetSystemLibrary=function()
                return {GetCommandLine=function()
                    return {ToString=function() return cmd end}
                end}
            end
            local stopped,closed,ticks=true,false,0
            io.open=function(path,mode)
                assert(path=="ue4ss/Mods/CaretakerCoop/io/crew_test_2/stop" and mode=="rb")
                if stopped then return {close=function() closed=true end} end
            end
            LoopInGameThreadWithDelay=function()ticks=ticks+1 end
            dofile(scripts.."/main.lua")
            assert(closed and ticks==0)
            stopped=false
            dofile(scripts.."/main.lua")
            assert(ticks==2)
        """)

    def test_all_modules_compile(self):
        events = set((ROOT / "events.txt").read_text().split())
        for path in (ROOT / "mod/Scripts").glob("*.lua"):
            src = path.read_text(encoding="utf-8-sig")
            self.lua.compile(src, name=path.name)
            self.assertFalse(set(re.findall(r'net.send\("(\w+)"', src)) - events)

    def test_init(self):
        self.lua.execute("""
            require('session').start('test1','host',function() end)
            assert(require('props').slotTag=='h')
            local peers=require('crew').peers
            assert(require('npc').peers==peers and require('swarms').peers==peers)
        """)

    def test_overlap(self):
        for case in ("crate", "helm", "quest", "materials"):
            with self.subTest(case=case):
                self.lua.globals().regression = case
                self.lua.execute((ROOT / "tests/gameplay.lua").read_text())

    def test_crew_rows(self):
        with tempfile.TemporaryDirectory() as td:
            io = Path(td)
            (io / "network.status").write_text("2,3,4")
            stats = io / "crew.status"
            stats.write_text("2|Mate|36|9|22|10\n3|Old|5|6|7|3600\n4|Bad|data")
            now = stats.stat().st_mtime
            rows = l.crew_rows(io, 1, "Skipper", now)
            self.assertEqual(rows[0][0], "Skipper")
            self.assertIn("36 ms ping", rows[1][2])
            self.assertIn("22 updates/s", rows[1][1])
            self.assertEqual(rows[2][2], "Waiting for movement")
            self.assertEqual(rows[3][2], "Waiting for world")
            self.assertEqual(l.crew_rows(io, 1, "", now+6)[1][0], "Open seat")

    def test_animation_timeline(self):
        self.lua.execute((ROOT / "tests/animation.lua").read_text())

    def test_swarm_death_confirmation_and_reuse(self):
        self.lua.execute((ROOT / "tests/swarm_sync.lua").read_text())

    def test_mine(self):
        self.lua.execute((ROOT / "tests/mine.lua").read_text())

    def test_equipment(self):
        self.lua.execute((ROOT / "tests/equipment.lua").read_text())

    def test_checkpoints(self):
        self.lua.execute((ROOT / "tests/checkpoint.lua").read_text())

    def test_long_session_cleanup(self):
        self.lua.execute((ROOT / "tests/retention.lua").read_text())

    def test_nearby_peer_drops(self):
        self.lua.execute("""
            local drops=require("drops")
            local function at(x) return {X=x,Y=0,Z=0} end
            local a={item="waste",loc=at(10)}
            local b={item="waste",loc=at(20)}
            local c={item="organic",loc=at(20)}
            local pending={a,b,c}
            assert(drops.matchDrop(pending,nil,"waste",at(21))==2)
            assert(drops.matchDrop(pending,nil,"organic",at(10))==3)
            assert(not drops.matchDrop(pending,nil,"waste",at(999)))
            a.entry={}
            assert(drops.matchDrop(pending,a,"waste",at(999))==1)
            assert(drops.matchDrop(pending,nil,"waste",at(10))==2)
            assert(not drops.matchDrop(pending,a,"organic",at(10)))
            assert(not drops.matchDrop({b,c},a,"waste",at(20)))
        """)

    def test_line_rendering(self):
        self.lua.execute((ROOT / "tests/line_render.lua").read_text())

    def test_deck_vehicle(self):
        self.lua.execute((ROOT / "tests/deck_motion.lua").read_text())

    def test_pause_frame_handoff(self):
        self.lua.execute("""
            local t,paused,n=5,false,0
            local timer,hook
            package.loaded.lifetime={
                loop=function(ms,f) assert(ms==16) timer=f end,
                hook=function(_,f) hook=f end}
            package.loaded.UEHelpers={GetGameplayStatics=function()
                return {IsGamePaused=function()return paused end} end}
            package.loaded.boat=nil
            local b=require("boat")
            b.init({},function()end,function()return {} end,function()return t end,true)
            b.addFrame(function() n=n+1 end)
            b.arm()
            hook()
            t=t+.017 timer()
            assert(n==1)
            paused=true
            timer()
            assert(n==2,"timer waited for half-second watchdog")
            for i=1,20 do t=t+.02 timer() end
            assert(n==22)
            paused=false
            t=t+.015 hook() timer()
            assert(n==23,"duplicate update after closing Escape")
        """)

    def test_cable_transitions(self):
        self.lua.execute((ROOT / "tests/cable_sync.lua").read_text())

    def test_actor_roster_and_deaths(self):
        self.lua.execute((ROOT / "tests/npc_sync.lua").read_text())

    def test_generator_links(self):
        self.lua.execute((ROOT / "tests/generator.lua").read_text())

    def test_storm_and_world_reload(self):
        self.lua.execute((ROOT / "tests/storm.lua").read_text())

    def test_compass(self):
        self.lua.execute("""
            local b=require("hud").bearing
            local a={X=0,Y=0,Z=0}
            assert(b(a,{X=0,Y=300,Z=400},0)=="Right 90 deg   5m  +4m")
            assert(b(a,{X=-100,Y=0,Z=0},-179)=="Ahead   1m")
            assert(b(a,{X=0,Y=-100,Z=0},90)=="Behind   1m")
        """)

    def test_crew_default_markers(self):
        self.lua.globals().case = "marker"
        self.lua.execute((ROOT / "tests/live_sync.lua").read_text())

    def test_movement_and_body_cable(self):
        self.lua.globals().case = "movement"
        self.lua.execute((ROOT / "tests/live_sync.lua").read_text())

    def test_passenger_on_construction(self):
        self.lua.globals().case = "passenger"
        self.lua.execute((ROOT / "tests/live_sync.lua").read_text())

    def test_hand_targets(self):
        self.lua.globals().case = "hands"
        self.lua.execute((ROOT / "tests/live_sync.lua").read_text())

    def test_grounded_recovery(self):
        self.lua.globals().case = "recovery"
        self.lua.execute((ROOT / "tests/live_sync.lua").read_text())

    def test_missing_deck(self):
        self.lua.globals().case = "deck"
        self.lua.execute((ROOT / "tests/live_sync.lua").read_text())

    def test_fast_landing(self):
        self.lua.globals().case = "flight"
        self.lua.execute((ROOT / "tests/live_sync.lua").read_text())

    def test_scrap(self):
        self.lua.execute((ROOT / "tests/scrap.lua").read_text())

    def test_world_handlers(self):
        self.lua.execute((ROOT / "tests/gameplay.lua").read_text())

    def test_recycling_progress(self):
        self.lua.execute((ROOT / "tests/recycle.lua").read_text())

    def test_crew(self):
        self.lua.execute("""
            function Rot(p,y,r) return {Pitch=p,Yaw=y,Roll=r} end
            local c=require('crew')
            c.init(1,function()end,function()end,{},function()end)
            assert(c.peers[1]==nil)
            for i=2,4 do
                local p=c.peers[i]
                assert(p and p.inv~=c.peers[2+i%3].inv)
                c.receive(i,{'pos','44','100','10','0','179',''})
                c.receive(i,{'pos','43','999','0','0','0',''})
                assert(#p.history==1 and p.history[1].x==100)
                local a=p.history[1]
                local b={x=120,y=0,z=0,yaw=-179,t=a.t+.2,deck=''}
                local z=c.sample({a,b},a.t+.1)
                assert(math.abs(z.x-110)<.01 and math.abs(z.yaw-180)<.01)
            end
            c.receive(2,{'left','0'})
            assert(#c.peers[2].history==0 and #c.peers[3].history==1)
        """)

    def test_properties(self):
        self.lua.execute("""
            local props=require('props')
            for _,tag in ipairs({'h','g','j','k'}) do
                props.slotTag=tag
                props.markOwn('-12')
                assert(props.wire('-12')==tag..'-12')
                assert(props.wire('42')=='42')
            end
        """)

    def test_bridge(self):
        with tempfile.TemporaryDirectory(dir=ROOT / ".local") as tmp:
            old = os.getcwd()
            os.chdir(tmp)
            try:
                d = Path("ue4ss/Mods/CaretakerCoop/io/test1")
                d.mkdir(parents=True)
                (d / "in.msg").write_bytes(b"3|pos|7|1|2|3|4|\n")
                self.lua.execute("""
                    local net=require('bridge')
                    net.init('test1')
                    net.read(function(id,m)
                        assert(id==3 and m[7]=='')
                        net.to(id,'pinvd','iron',nil,'test')
                    end,error)
                    net.flush()
                """)
                self.assertEqual(
                    (d / "out.msg").read_bytes(), b"3|pinvd|1|iron||test\n"
                )
            finally:
                os.chdir(old)


if __name__ == "__main__":
    unittest.main()
