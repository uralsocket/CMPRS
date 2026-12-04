from pathlib import Path
import urllib.request,hashlib,tarfile,subprocess,os,shutil
r=Path(__file__).resolve().parents[1];root=r.parent;src=r/'ThirdPartySources';b=Path(os.environ.get('CMPRS_ENGINE_WORKDIR','/private/tmp/cmprs-engine-210'));b.mkdir(exist_ok=True);source=b/'source';source.mkdir(exist_ok=True)
f=src/'x265_4.3.tar.gz';sha='83c53e4c8bbb8f1e33ed59e10a7d621d1d7801ca853910c3eb41f038b8ffb121'
if not f.exists():urllib.request.urlretrieve('https://github.com/Multicorewareinc/x265/releases/download/4.3/x265_4.3.tar.gz',f)
assert hashlib.sha256(f.read_bytes()).hexdigest()==sha
for file in src.glob('*.tar.*'):
 with tarfile.open(file) as z:z.extractall(source,filter='data')
cmake=r/'EngineTools/bin/cmake';prefix=b/'prefix';prefix.mkdir(exist_ok=True)
env=dict(os.environ,MACOSX_DEPLOYMENT_TARGET='13.0',CFLAGS='-mmacosx-version-min=13.0',LDFLAGS='-mmacosx-version-min=13.0',PATH=str(cmake.parent)+os.pathsep+os.environ['PATH'])
def run(args,cwd):
 print(' '.join(map(str,args)),flush=True);subprocess.run(list(map(str,args)),cwd=cwd,env=env,check=True)
for name,configure in [('pkgconf', ['--disable-shared','--enable-static']),('x264',['--host=aarch64-apple-darwin','--enable-static','--disable-cli','--bit-depth=all'])]:
 d=b/name;d.mkdir(exist_ok=True);folder=next(source.glob(name+'-*'));run([folder/'configure','--prefix='+str(prefix)]+configure,d);run(['make','-j8'],d);run(['make','install'],d)
run([cmake.parent/'meson','setup',*(['--reconfigure'] if (b/'dav1d/meson-private/coredata.dat').exists() else []),b/'dav1d',source/'dav1d-1.5.1','--prefix='+str(prefix),'--default-library=static','--buildtype=release','-Denable_tools=false','-Denable_tests=false'],b)
run([cmake.parent/'ninja','-C',b/'dav1d','-j8'],b);run([cmake.parent/'ninja','-C',b/'dav1d','install'],b)
xsource=next(source.glob('x265*'))/'source';d8=b/'x265-8';d10=b/'x265-10'
base=['-DCMAKE_BUILD_TYPE=Release','-DCMAKE_OSX_DEPLOYMENT_TARGET=13.0','-DENABLE_SHARED=OFF','-DENABLE_CLI=OFF','-DCMAKE_INSTALL_PREFIX='+str(prefix)]
run([cmake,'-S',xsource,'-B',d10,*base,'-DHIGH_BIT_DEPTH=ON','-DEXPORT_C_API=OFF','-DENABLE_HDR10_PLUS=ON'],b);run([cmake,'--build',d10,'--parallel','8'],b)
d8.mkdir(exist_ok=True);shutil.copy2(d10/'libx265.a',d8/'libx265_main10.a')
run([cmake,'-S',xsource,'-B',d8,*base,'-DLINKED_10BIT=ON','-DEXTRA_LIB=x265_main10.a','-DEXTRA_LINK_FLAGS=-L.'],b);run([cmake,'--build',d8,'--parallel','8'],b)
shutil.copy2(d8/'libx265.a',d8/'libx265_main.a');run(['libtool','-static','-o',d8/'libx265.a',d8/'libx265_main.a',d8/'libx265_main10.a'],b);run([cmake,'--install',d8],b)
d=b/'ffmpeg';d.mkdir(exist_ok=True);env['PKG_CONFIG_PATH']=str(prefix/'lib/pkgconfig')
run([source/'ffmpeg-8.0.1/configure','--prefix='+str(prefix),'--pkg-config='+str(prefix/'bin/pkgconf'),'--pkg-config-flags=--static','--extra-cflags=-I'+str(prefix/'include')+' -mmacosx-version-min=13.0','--extra-ldflags=-L'+str(prefix/'lib')+' -mmacosx-version-min=13.0','--extra-libs=-liconv -lc++','--arch=arm64','--target-os=darwin','--enable-gpl','--enable-libx264','--enable-libx265','--enable-libdav1d','--enable-gray','--disable-autodetect','--enable-zlib','--enable-bzlib','--enable-iconv','--enable-videotoolbox','--enable-audiotoolbox','--disable-network','--disable-ffplay','--disable-doc','--disable-debug','--disable-shared','--enable-static'],d)
run(['make','-j8'],d);run(['make','install'],d)
for name in ['ffmpeg','ffprobe']:
 shutil.copy2(prefix/'bin'/name,r/'Resources/bin'/name);run(['codesign','--force','--sign','-',r/'Resources/bin'/name],b)
print('STATIC X264/X265 ENGINES READY',flush=True)
