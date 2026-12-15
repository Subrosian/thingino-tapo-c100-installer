#!/usr/bin/env bash
set -euo pipefail
umask 077
if [[ $EUID == 0 ]]; then
	echo 'Run as your normal user, not root.' >&2; exit 1
fi
if ! command -v python3 >/dev/null || ! python3 -c 'import serial' 2>/dev/null; then
	while true; do
		read -r -p 'Install Python/pyserial on Debian or Ubuntu? [y/N] ' answer
		case ${answer,,} in
			y|yes) break ;;
			n|no|cancel|'') exit 1 ;;
			*) echo 'Enter y or n, or CANCEL to abort.' ;;
		esac
	done
	sudo apt-get update
	sudo apt-get install -y python3 python3-serial util-linux coreutils
fi
if ! command -v sfdisk >/dev/null || ! command -v mkfs.vfat >/dev/null || ! command -v udevadm >/dev/null; then
	while true; do
		read -r -p 'Install SD formatting tools on Debian or Ubuntu? [y/N] ' answer
		case ${answer,,} in
			y|yes) break ;;
			n|no|cancel|'') exit 1 ;;
			*) echo 'Enter y or n, or CANCEL to abort.' ;;
		esac
	done
	sudo apt-get install -y fdisk dosfstools udev
fi
# The embedded Python handles serial protocol, validation and inventory.
exec python3 - "$@" 3<&0 <<'PY'
import argparse, csv, datetime, hashlib, json, os, pathlib, re, shutil, subprocess, sys, tempfile, time, urllib.request, zlib
import serial
N=8388608
ROOT=pathlib.Path.home()/'thingino-backups'
STABLE_TAG='firmware-2026-11-05'
ALTERNATIVE_TAG='firmware-2026-09-10'
AUGUST_TAG='firmware-2026-08-14'
DEVELOPMENT_TAG='master-2026-12-04'
LATEST_TAG='firmware-2026-12-13'
BASE='https://github.com/themactep/thingino-firmware/releases/download/'
TTY=os.fdopen(3,'r')
PROMPT=re.compile(rb'(?m)^(?:[\w .:/()-]{0,55})[>#] ?\s*\Z')
BAD=re.compile(r'(?im)unknown command|not supported|\bfailed\b|\berror\b|\btimeout\b|\busage:|\bnot found\b')

COLOR=sys.stdout.isatty() and not os.environ.get('NO_COLOR') and os.environ.get('TERM')!='dumb'
VERBOSE=False
FLASH_MODELS=('XM25QH64C','EN25QX64A','EN25QH64')
FLASH_CAPACITY=r'(?:\b8\s*Mi?B\b|\b8192\s*Ki?B\b|\b8388608\s*bytes\b)'
FLASH_EXPECT=r'(?:'+FLASH_CAPACITY+r'|SF:\s*Detected\s+(?:'+'|'.join(FLASH_MODELS)+r')\b)'
DIAG={}
def capture_storage(out,source):
	# Keep only storage-related lines; never include the environment or MAC.
	lines=[line.strip() for line in out.replace('\r','').splitlines() if re.search(r'SF:|manufacturer|SPI flash|JEDEC',line,re.I)]
	DIAG['storage_lines']=lines[-12:]
	DIAG['source']=source
	model=re.search(r'SF:\s*Detected\s+([\w.-]+)',out,re.I)
	manufacturer=re.search(r'\bmanufacturer\s*[:=]?\s*((?:0x)?[0-9a-f]+)\b',out,re.I)
	DIAG['chip']=model.group(1) if model else 'Not identified'
	DIAG['manufacturer']=manufacturer.group(1) if manufacturer else 'Not reported'
	if re.search(FLASH_CAPACITY,out,re.I): DIAG['capacity']='8 MiB (reported by U-Boot)'
	elif model and model.group(1).upper() in FLASH_MODELS: DIAG['capacity']='8 MiB (recognized model)'
	else: DIAG['capacity']='Unknown / not verified'

def storage_summary(result):
	if not DIAG: return
	print('\n--- Camera storage diagnostics ---',flush=True)
	for label,key in (('Hardware revision','revision'),('Bootloader','bootloader'),('SPI flash chip','chip'),('Manufacturer ID','manufacturer'),('Flash capacity','capacity'),('Probe compatibility','probe'),('Identification source','source'),('UART log','log')):
		print(label+': '+str(DIAG.get(key,'Not available')),flush=True)
	for line in DIAG.get('storage_lines',[]): print('  '+line,flush=True)
	print('Run result: '+result+'\n----------------------------------',flush=True)
	DIAG.clear()
STAGES=('Camera & firmware','Read stock firmware','Detect SD & verify backup','Identify & archive','Prepare installation SD','Flash & verify','First boot')
def paint(s,code): return '\033['+code+'m'+s+'\033[0m' if COLOR else s
def stage(n):
	print('\n  '+paint('Tapo C100 → Thingino','1;36')+'  '+paint(f'{n}/{len(STAGES)}','2'))
	print('  '+paint('━'*n+'─'*(len(STAGES)-n),'36')+'  '+paint(STAGES[n-1],'1'),flush=True)
def ok(s): print('  '+paint('✓','32')+' '+s,flush=True)
def info(s): print('  '+paint('›','36')+' '+s,flush=True)
def ask(s):
	print('  '+paint(s,'1')+' ',end='',flush=True)
	x=TTY.readline()
	if not x: raise EOFError('Input closed')
	x=x.strip()
	if x.upper()=='CANCEL': raise RuntimeError('Cancelled by user')
	return x

def confirm(prompt,expected):
	while True:
		if ' '.join(ask(prompt).split())==expected: return
		info('Incorrect confirmation. Type '+expected+' exactly, or CANCEL to abort.')

def yesno(prompt):
	while True:
		x=ask(prompt).lower()
		if x in ('y','yes'): return True
		if x in ('','n','no'): return False
		info('Enter y or n, or CANCEL to abort.')

def require(ok,msg):
	if not ok: raise RuntimeError(msg)

def run(*args):
	return subprocess.check_output(args)

def sha(b): return hashlib.sha256(b).hexdigest()
def crc(b): return '%08x'%(zlib.crc32(b)&0xffffffff)
def private(p):
	p.mkdir(mode=0o700,parents=True,exist_ok=True)
	require(p.is_dir() and not p.is_symlink() and p.stat().st_uid==os.getuid(), 'Unsafe archive directory: '+str(p))
	p.chmod(0o700)

def select_release(rev):
	if not rev.startswith('4.'):
		info('Select firmware release:')
		info('1) November 5, 2026 — normal stable (default)')
		info('2) December 13, 2026 — newest stable (runtime not yet verified on 5.X)')
		while True:
			choice=ask('Firmware release [1/2, default 1]:')
			if choice in ('','1'): return STABLE_TAG
			if choice=='2': return LATEST_TAG
			info('Enter 1 or 2, or CANCEL to abort.')
	info('Select firmware release:')
	info('1) November 5, 2026 — original stable (256 KiB data; overlay failed on tested v4.60)')
	info('2) August 14, 2026 — recommended stable alternative (704 KiB data)')
	info('3) December 13, 2026 — newest pinned stable (256 KiB data; same JFFS2 space problem)')
	info('4) December 4, 2026 — recommended development build (768 KiB data; default)')
	info('5) September 10, 2026 — legacy stable alternative (448 KiB data)')
	info('Why the alternatives? November and December stable T31 images leave only four 64 KiB erase blocks (256 KiB).')
	info('On a tested v4.60, JFFS2 refused to mount, leaving the root filesystem read-only and preventing persistent settings.')
	info('December 4 development allocates 12 blocks; August 14 stable allocates 11, above the five-block mount minimum.')
	info('Recommended for v4.60; precautionary default for other supported 4.X revisions sharing the same image.')
	info('Partition checks passed for options 2 and 4; runtime and persistence remain unverified. Development builds may have regressions.')
	info('September 10 has seven blocks but a network watchdog reboot was observed during testing.')
	while True:
		choice=ask('Firmware release [1/2/3/4/5, default 4]:')
		if choice=='1':
			info('Warning: November T31 image has insufficient JFFS2 space on tested v4.60.')
			return STABLE_TAG
		if choice=='2': return AUGUST_TAG
		if choice=='3':
			info('WARNING: December stable T31 image also allocates only four 64 KiB data blocks; persistent settings are expected to fail on the tested v4.60 geometry.')
			return LATEST_TAG
		if choice in ('','4'): return DEVELOPMENT_TAG
		if choice=='5': return ALTERNATIVE_TAG
		info('Enter 1, 2, 3, 4 or 5, or CANCEL to abort.')

def archived_release(meta,name):
	allowed=(STABLE_TAG,ALTERNATIVE_TAG,LATEST_TAG,AUGUST_TAG,DEVELOPMENT_TAG) if meta['variant']=='t31l_sc2336_rtl8188ftv' else (STABLE_TAG,LATEST_TAG)
	matches=[tag for tag in allowed if meta['firmware_url']==BASE+tag+'/'+name]
	require(len(matches)==1,'Unknown or mismatched archived firmware URL')
	return matches[0]

def firmware(name,tag):
	require(tag in (STABLE_TAG,ALTERNATIVE_TAG,LATEST_TAG,AUGUST_TAG,DEVELOPMENT_TAG),'Unknown firmware release')
	cache=ROOT/'.firmware-cache'/tag
	private(cache)
	url=BASE+tag+'/'+name
	def fetch(u, limit):
		with urllib.request.urlopen(urllib.request.Request(u,headers={'User-Agent':'C100-batch-installer'}),timeout=60) as r:
			data=r.read(limit+1)
		require(len(data)<=limit,'Download too large')
		return data
	# Fetch published checksum every time; do not trust an unverified cache.
	checksum=fetch(url+'.sha256sum',65536).decode('ascii')
	matches=re.findall(r'(?im)^([0-9a-f]{64})\s+\*?([^\r\n]+)',checksum)
	digests=[h.lower() for h,f in matches if pathlib.PurePosixPath(f.strip()).name==name]
	require(len(digests)==1,'No unique matching upstream SHA-256 checksum')
	p=cache/name
	if p.is_file() and not p.is_symlink() and sha(p.read_bytes())==digests[0]:
		data=p.read_bytes(); print('Using verified cached firmware.')
	else:
		print('Downloading '+url,flush=True); data=fetch(url,N)
		require(len(data)==N and sha(data)==digests[0],'Firmware length/checksum mismatch')
		p.write_bytes(data)
	require(len(data)==N,'Firmware is not 8 MiB')
	return data,url

class UART:
	def __init__(self,port,log):
		self.s=serial.Serial(port,115200,timeout=.05,write_timeout=2,exclusive=True, rtscts=False,dsrdtr=False,xonxoff=False)
		self.log=log; self.prompt=None
	def close(self): self.s.close()
	def send(self,b): self.s.write(b); self.s.flush()
	def get(self):
		b=self.s.read(max(1,self.s.in_waiting))
		if b:
			self.log.write(b); self.log.flush()
		return b
	def boot(self):
		for key in ('bootloader','chip','manufacturer','capacity','source','storage_lines','probe'): DIAG.pop(key,None)
		print('Apply camera power now; waiting for autoboot (60 seconds).',flush=True)
		end=time.monotonic()+60; buf=b''; sent=0; interrupt=None; received=0
		while time.monotonic()<end:
			chunk=self.get(); received+=len(chunk); buf=(buf+chunk)[-32768:]
			if interrupt is None:
				if b'Press Ctrl-C now to interrupt boot' in buf:
					interrupt=b'\x03'; info('Thingino autoboot detected; sending Ctrl-C.')
				elif b'Autobooting' in buf:
					interrupt=b'slp'; info('Stock autoboot detected; sending slp.')
			m=PROMPT.search(buf)
			if m and interrupt and re.fullmatch(rb'isvp_t(?:23|31)#',m.group().strip()):
				self.prompt=m.group().strip(); self.boot_text=buf.decode('ascii','replace'); DIAG['bootloader']=self.prompt.decode('ascii','replace'); capture_storage(self.boot_text,'U-Boot startup'); break
			if b'Starting kernel' in buf:
				raise RuntimeError('Linux boot started before U-Boot could be interrupted; power off and retry')
			if interrupt and sent<6:
				self.send(interrupt); sent+=1; time.sleep(.08)
		else:
			if received: print('Last UART startup response: '+repr(buf[-2048:].decode('ascii','replace')),flush=True)
			raise RuntimeError(f'No U-Boot prompt detected ({received} UART bytes received); inspect UART log and retry from power off')
		# Clear partial input and prove this is U-Boot, not a Linux shell.
		self.send(b'\x03\r'); time.sleep(.25)
		while self.s.in_waiting: self.get()
		out=self.cmd('help',check=False)
		require(re.search(r'(?m)^sf\s',out) and re.search(r'(?m)^mmc\s',out),'Not a recognized U-Boot shell')
		return out
	def cmd(self,command,expect=None,timeout=25,check=True):
		info(command); self.send(command.encode()+b'\r'); buf=b''; end=time.monotonic()+timeout
		while time.monotonic()<end:
			buf+=self.get()
			if buf.rstrip().endswith(self.prompt) and b'\n' in buf:
				out=buf.decode('ascii','replace').replace('\r','')
				# Require the command echo so a stale prompt cannot count as success.
				if command not in out: continue
				if command=='sf probe 0': capture_storage(out,'sf probe 0')
				if VERBOSE: print(out.strip(),flush=True)
				if (check and BAD.search(out)) or (expect and not re.search(expect,out,re.I|re.M)):
					if not VERBOSE: print('UART response:\n'+out.strip(),flush=True)
					raise RuntimeError(('U-Boot reported an error: ' if check and BAD.search(out) else 'Unexpected response: ')+command)
				ok('Command completed'); return out
		if command=='sf probe 0' and buf: capture_storage(buf.decode('ascii','replace'),'sf probe 0 (incomplete)')
		if buf:
			print('Last UART response (up to 2048 bytes): '+repr(buf[-2048:].decode('ascii','replace')),flush=True)
		else: info('No UART response received before timeout.')
		raise RuntimeError('Timed out waiting for command completion: '+command)
	def profile(self,variant):
		family='t31' if variant.startswith('t31') else 't23'
		require(self.prompt.lower()==('isvp_'+family+'#').encode(),'Bootloader does not match selected firmware profile: '+repr(self.prompt))
		if family=='t31':
			# The observed T31 U-Boot reserves its heap above 0x81f90000.
			# Require the reported RAM and reservation layout before using lower buffers.
			require(re.search(r'DRAM:\s+64\s+MiB',self.boot_text,re.I),'T31 RAM size not confirmed; inspect UART log')
			bounds=re.findall(r'(?:Reserving[^\r\n]*?\bat:|Stack Pointer at:)\s*(?:0x)?([0-9a-f]{8})\b',self.boot_text,re.I)
			require(re.search(r'Reserving[^\r\n]*malloc\(\)',self.boot_text,re.I) and re.search(r'Stack Pointer at:',self.boot_text,re.I) and len(bounds)>=2 and min(int(x,16) for x in bounds)>=0x81900000,'T31 reserved RAM layout not confirmed safe; inspect UART log')
			return '0x81000000'
		return '0x82000000'
	def probe(self):
		DIAG['probe']='Not completed'
		try:
			self.cmd('sf probe 0',FLASH_EXPECT)
		except Exception:
			DIAG['probe']='Rejected / failed'; raise
		DIAG['probe']='Accepted'
		info('SPI flash: '+DIAG.get('chip','Not identified')+'; '+DIAG.get('capacity','Unknown'))
	def readflash(self,addr):
		self.cmd('sf read '+addr+' 0 0x800000',r'8388608\s+bytes.*Read:\s*OK',120)
	def crc(self,addr):
		out=self.cmd('crc32 '+addr+' 0x800000',r'==>\s*[0-9a-f]{8}',120)
		return re.search(r'==>\s*([0-9a-f]{8})',out,re.I).group(1).lower()

# Track media insertion, including a card inserted into an already attached empty reader.
# Backup selection is read-only and requires the exact camera-side CRC before acceptance.
def disks():
	rows=json.loads(run('lsblk','-a','-J','--tree','-b','-o','PATH,TYPE,RM,TRAN,SIZE,FSTYPE,MOUNTPOINTS,MAJ:MIN'))['blockdevices']
	return {r['path']:r for r in rows if r['type']=='disk'}
def eligible(r):
	return (str(r.get('rm')).lower() in ('1','true') or r.get('tran')=='usb' or re.fullmatch(r'/dev/mmcblk[0-9]+',r['path'])) and int(r.get('size') or 0)>=N+8192
def signature(r): return (r.get('maj:min'),r.get('size'))
def new_media(before,current):
	return [r for p,r in current.items() if eligible(r) and (p not in before or signature(r)!=signature(before[p]))]
def read_backup(d):
	return run('sudo','-n','dd','if='+d['path'],'bs=512','skip=16','count=16384','iflag=fullblock','status=none')
def insert_card(message,expected_crc=None):
	# Snapshot before instructing insertion; unchanged host disks never qualify.
	before=disks()
	info(message+' No Enter needed after insertion.')
	info('Waiting for new media (up to 5 minutes; Ctrl-C cancels).')
	end=time.monotonic()+300; seen={}; last=None; stable=0; report=0
	while time.monotonic()<end:
		current=disks()
		if expected_crc is not None and time.monotonic()>=report:
			info('Visible disks: '+(', '.join(f"{p} ({r.get('size')} bytes, eligible={eligible(r)})" for p,r in current.items()) or 'none'))
			report=time.monotonic()+15
		# A removed card can be reinserted with the same device path and size.
		before={p:r for p,r in before.items() if p in current and signature(r)==signature(current[p])}
		candidates=([r for r in current.values() if eligible(r)] if expected_crc is not None else new_media(before,current))
		key=tuple(sorted((r['path'],signature(r)) for r in candidates))
		stable=stable+1 if key==last else 0; last=key
		if stable>=2 and candidates:
			if expected_crc is None:
				require(len(candidates)==1,'Multiple new disks; remove extras and restart safely')
				d=candidates[0]; ok('Detected '+d['path']+' ('+str(d['size'])+' bytes)'); return d
			for d in candidates:
				k=(d['path'],signature(d))
				if k in seen and time.monotonic()-seen[k]<8: continue
				info('Checking '+d['path']+' against camera CRC32 '+expected_crc)
				try: stock=read_backup(d)
				except subprocess.CalledProcessError:
					info('Read unavailable; retrying (check reader and sudo permissions).'); continue
				if len(stock)==N and len(set(stock))>1 and crc(stock)==expected_crc:
					# Return the very bytes verified, not a second read from a possibly swapped card.
					ok('Backup media detected: '+d['path']); ok('Camera and host CRC32 match: '+expected_crc); return d,stock
				seen[k]=time.monotonic(); info('CRC mismatch; not the expected backup. Remove it and insert the correct card.')
		seen={k:v for k,v in seen.items() if k in {(r['path'],signature(r)) for r in candidates}}
		time.sleep(.75)
	raise RuntimeError('No matching SD card detected within 5 minutes. No camera flash attempted in this stage.')

def device_mac(log,stock):
	# A unique candidate is used automatically; the physical label remains authoritative.
	pattern=rb'(?i)(?<![0-9a-f])(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}(?![0-9a-f])'
	found=set()
	for data in (log,stock):
		for m in re.findall(pattern,data):
			v=re.sub(rb'[:-]',b'',m).decode().upper()
			if v not in ('000000000000','FFFFFFFFFFFF','000023344568','00D0D0009527') and not int(v[:2],16)&1: found.add(v)
	found=sorted(found)
	if len(found)==1:
		ok('Automatically detected MAC: '+found[0])
		info('MAC inferred from backup/log; check against camera label when convenient.')
		return found[0],found
	for i,m in enumerate(found[:30],1): print(f'{i}) {m}')
	while True:
		x=ask('Enter candidate NUMBER only if it matches the bottom label, or enter the label MAC:')
		if x.isdigit() and 1<=int(x)<=min(30,len(found)): x=found[int(x)-1]
		x=re.sub(r'[:-]','',x).upper()
		if re.fullmatch(r'[0-9A-F]{12}',x) and x not in ('000000000000','FFFFFFFFFFFF','000023344568','00D0D0009527') and not int(x[:2],16)&1: return x,found
		print('Invalid MAC address.')

def disk_token(d):
	# Linux disk sequence changes when a block device is replaced.
	p=pathlib.Path('/sys/class/block')/pathlib.Path(d['path']).name
	return (signature(d), (p/'diskseq').read_text().strip())

def descendants(r):
	yield r
	for child in r.get('children',[]): yield from descendants(child)

def prepare_card(d,data,work,stock,resuming=False,skipbackup=False):
	path=d['path']; token=disk_token(d)
	require(eligible(d) and not re.fullmatch(r'/dev/mmcblk[0-9]+boot[0-9]+',path),'Not eligible removable media')
	def current():
		r=disks().get(path)
		require(r is not None and disk_token(r)==token,'SD device changed; stopping')
		for node in descendants(r):
			require(node['type'] in ('disk','part'),'Card contains active mapped storage')
			holders=pathlib.Path('/sys/class/block')/pathlib.Path(node['path']).name/'holders'
			require(holders.is_dir() and not any(holders.iterdir()),'Card has active block device holders')
			for m in node.get('mountpoints') or []:
				if m: require(m.startswith(('/media/','/run/media/')),'Refusing disk with non-removable mount: '+m)
		return r
	def unmount():
		for node in reversed(list(descendants(current()))):
			if any(node.get('mountpoints') or []): subprocess.check_call(['sudo','umount',node['path']])
		for node in descendants(current()): require(not any(node.get('mountpoints') or []),'Card still mounted')
	# Verify the archived bytes again, and require the exact same bytes on the card.
	if not skipbackup:
		require((work/'stock.bin').read_bytes()==stock and (work/'stock.sha256').read_text().split()[0]==sha(stock),'Archived backup verification failed')
	current()
	if skipbackup:
		info('No backup mode: selected installation SD '+path+'; ALL SD contents will be erased.')
	elif not resuming:
		require(read_backup(d)==stock,'SD no longer contains the verified backup')
		info('Reusing verified backup SD '+path+'; all SD contents will be erased.')
	else:
		info('Resume: archived backup verified; selected installation SD '+path+'; ALL SD contents will be erased.')
	confirmation='FORMAT '+path if resuming or skipbackup else 'FORMAT'
	confirm('Type '+confirmation+' to format the selected card as MBR/FAT32:',confirmation)
	subprocess.check_call(['sudo','-v']); unmount(); current()
	if not resuming and not skipbackup: require(read_backup(d)==stock,'SD contents changed before formatting')
	os.sync()  # Flush the archived backup before destroying the SD copy.
	current()
	# Normal mode requires backup-matched media; resume requires newly inserted media and exact path confirmation.
	subprocess.run(['sudo','sfdisk','--wipe','always','--wipe-partitions','always',path],input=b'label: dos\nunit: sectors\n\nstart=2048, type=c\n',check=True)
	subprocess.check_call(['sudo','udevadm','settle'])
	end=time.monotonic()+60
	while True:
		r=current(); parts=[p for p in r.get('children',[]) if p['type']=='part']
		if len(parts)==1 and os.path.exists(parts[0]['path']): break
		require(time.monotonic()<end,'New partition not detected; check lsblk --tree and keep the archived backup'); time.sleep(.5)
	part=parts[0]['path']; unmount(); current()
	subprocess.check_call(['sudo','mkfs.vfat','-F','32','-n','THINGINO',part])
	subprocess.check_call(['sudo','udevadm','settle']); unmount(); current()
	with tempfile.TemporaryDirectory(prefix='thingino-sd-') as mount:
		f=str(pathlib.Path(mount)/'upg.bin')
		subprocess.check_call(['sudo','mount','-t','vfat','-o','rw,umask=077,nosuid,nodev,noexec',part,mount])
		try:
			# Write the verified bytes as root, not as the unprivileged Python user.
			subprocess.run(['sudo','tee',f],input=data,stdout=subprocess.DEVNULL,check=True)
			os.sync()
		finally: subprocess.check_call(['sudo','umount',mount])
		current()
		subprocess.check_call(['sudo','mount','-t','vfat','-o','ro,umask=077,nosuid,nodev,noexec',part,mount])
		try:
			actual=subprocess.check_output(['sudo','cat',f])
			require(len(actual)==len(data) and sha(actual)==sha(data),'SD firmware verification failed')
		finally: subprocess.check_call(['sudo','umount',mount])
	ok('MBR/FAT32 card prepared; firmware SHA-256 verified after remount')

def one(port,resume=None,skipbackup=False):
	if resume is not None:
		work=pathlib.Path(resume).expanduser().resolve()
		require(work.parent==ROOT.resolve() and work.name.startswith('.pending-'), 'Select a pending archive inside ~/thingino-backups')
		status=work/'status.txt'
		require(status.read_text().strip()=='backup pending','Archive is not in backup pending state')
		meta=json.loads((work/'device.json').read_text()); rev=meta['hardware']; variant=meta['variant']; url=meta['firmware_url']
		log=(work/'uart.log').read_text(errors='replace')
		matches=re.findall(r'==>\s*([0-9a-f]{8})',log,re.I)
		require(len(matches)==1 and re.search(r'16384\s+blocks\s+writ(?:e|ten):\s*OK',log,re.I),'No confirmed SD write and unique camera CRC in pending UART log')
		stock_crc=matches[0].lower(); data=None
		info('Recovering backup only; camera flash will not be touched. CRC32: '+stock_crc)
	else:
		stage(1)
		while True:
			rev=ask('Hardware revision (4.20, 4.26, 4.60, 4.80, 5.0, 5.4, 5.6):').lower().removeprefix('v')
			if rev in ('4.20','4.26','4.60','4.80'): variant='t31l_sc2336_rtl8188ftv'; break
			if rev in ('5.0','5.4','5.6'): variant='t23n_sc2336p_wq9001'; break
			info('Unsupported/unknown revision. Enter a listed revision or CANCEL.')
		DIAG['revision']=rev
		tag=select_release(rev)
		info('Selected firmware: '+tag)
		data,url=firmware('thingino-tplink_tapo_c100_'+variant+'.bin',tag)
		work=pathlib.Path(tempfile.mkdtemp(prefix='no-backup-' if skipbackup else '.pending-',dir=ROOT)); print('Run archive: '+str(work)); DIAG['log']=str(work/'uart.log')
		status=work/'status.txt'; status.write_text('backup skipped; preflight pending\n' if skipbackup else 'backup pending\n')
		meta={'hardware':rev,'variant':variant,'port':port,'firmware_url':url,'started_utc':datetime.datetime.now(datetime.timezone.utc).isoformat()}
		(work/'device.json').write_text(json.dumps(meta,indent=2)+'\n')
		if skipbackup:
			meta['backup_skipped']=True
			(work/'device.json').write_text(json.dumps(meta,indent=2)+'\n')
			info('WARNING: No factory backup will be created. Existing backups are not modified.')
			confirm('Without a verified backup, restoring this camera may be impossible. Type SKIPBACKUP:','SKIPBACKUP')
			info('Camera preflight (backup stages 2–4 skipped).')
			ask('Camera OFF, connect 3.3V UART (no VCC). No SD needed in camera. Press Enter when ready.')
			with (work/'uart.log').open('ab') as log:
				u=UART(port,log)
				try:
					u.boot(); u.profile(variant); u.probe()
					u.readflash('0x80600000'); original_crc=u.crc('0x80600000')
				finally: u.close()
			meta['preflight_crc32']=original_crc
			(work/'device.json').write_text(json.dumps(meta,indent=2)+'\n')
			(work/'upg.bin').write_bytes(data); (work/'firmware.sha256').write_text(sha(data)+'  upg.bin\n')
			status.write_text('backup skipped; preflight verified\n')
			ask('Power OFF camera and remove installation SD from Linux reader if present. Press Enter.')
			d=insert_card('Insert disposable installation SD into Linux reader.')
			finish(port,work,None,None,original_crc,data,d,skipbackup=True)
			return
		stage(2)
		ask('Camera OFF, connect 3.3V UART (no VCC), insert disposable BACKUP SD. Press Enter when ready.')
		confirm('Backup SD contents will be destroyed. Type BACKUP:','BACKUP')
		with (work/'uart.log').open('ab') as log:
			u=UART(port,log)
			try:
				u.boot(); u.cmd('printenv',check=False); u.profile(variant); u.probe()
				u.cmd('mw.b 0x80600000 0xff 0x800000'); u.readflash('0x80600000'); stock_crc=u.crc('0x80600000')
				u.cmd('mmc dev 0')
				# Erase only the raw backup region on the explicitly authorized disposable SD.
				info('Erasing 8 MiB backup region on SD (up to 3 minutes).')
				u.cmd('mmc erase 0x10 0x4000',r'16384\s+blocks\s+erase(?:d)?:\s*OK',180)
				# Host-side full-length CRC verification remains mandatory before formatting/flashing.
				info('Writing 8 MiB stock backup to erased SD region (up to 5 minutes).')
				u.cmd('mmc write 0x80600000 0x10 0x4000',r'16384\s+blocks\s+writ(?:e|ten):\s*OK',300)
			finally: u.close()
	stage(3)
	subprocess.check_call(['sudo','-v'])
	d,stock=insert_card('Power OFF camera, remove backup SD and insert it into the Linux reader.',stock_crc)
	(work/'stock.bin').write_bytes(stock)
	require(len(stock)==N and len(set(stock))>1 and crc(stock)==stock_crc,'Backup invalid or camera/host CRC mismatch; no flash attempted')
	(work/'stock.sha256').write_text(sha(stock)+'  stock.bin\n'); status.write_text('backup verified against camera CRC32\n')
	ok('SHA-256 saved: '+sha(stock))
	stage(4)
	mac,found=device_mac((work/'uart.log').read_bytes(),stock)
	meta.update(factory_mac=mac,stock_crc32=stock_crc,stock_sha256=sha(stock),mac_candidates=found)
	(work/'device.json').write_text(json.dumps(meta,indent=2)+'\n')
	parent=ROOT/mac; private(parent)
	final=parent/(datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ')+'-'+work.name.split('-')[-1])
	require(not final.exists(),'Archive collision'); work.rename(final); work=final; status=work/'status.txt'; print('Verified archive: '+str(work))
	DIAG['log']=str(work/'uart.log')
	if resume is not None: return
	(work/'upg.bin').write_bytes(data); (work/'firmware.sha256').write_text(sha(data)+'  upg.bin\n')
	finish(port,work,mac,stock,stock_crc,data,d)

def resume_flash(port,archive):
	work=pathlib.Path(archive).expanduser().resolve()
	require(work.parent.parent==ROOT.resolve() and re.fullmatch(r'[0-9A-F]{12}',work.parent.name),'Select a MAC-specific run directory inside ~/thingino-backups')
	require((work/'status.txt').read_text().strip()=='backup verified against camera CRC32','Archive is not in verified backup state')
	meta=json.loads((work/'device.json').read_text()); mac=meta['factory_mac']; stock=(work/'stock.bin').read_bytes(); stock_crc=meta['stock_crc32']
	require(mac==work.parent.name and len(stock)==N and crc(stock)==stock_crc and sha(stock)==meta['stock_sha256'],'Archived backup mismatch')
	DIAG.update(revision=meta['hardware'],log=str(work/'uart.log'))
	variant=meta['variant']; require(variant in ('t23n_sc2336p_wq9001','t31l_sc2336_rtl8188ftv'),'Unknown firmware profile')
	name='thingino-tplink_tapo_c100_'+variant+'.bin'
	tag=archived_release(meta,name)
	info('Resuming archived firmware release: '+tag)
	data,url=firmware(name,tag)
	require((work/'upg.bin').read_bytes()==data,'Firmware differs from archived image')
	require((work/'stock.sha256').read_text().split()[0]==sha(stock),'Archived checksum file mismatch')
	stage(3); ok('Archived backup verified: '+stock_crc); info('Raw backup on SD is not required in resume mode.')
	ask('Remove installation SD from Linux reader now, then press Enter. Reinsert only when prompted.')
	d=insert_card('Insert disposable installation SD into Linux reader.')
	finish(port,work,mac,stock,stock_crc,data,d,resuming=True)

def finish(port,work,mac,stock,stock_crc,data,d,resuming=False,skipbackup=False):
	status=work/'status.txt'
	stage(5)
	prepare_card(d,data,work,stock,resuming=resuming,skipbackup=skipbackup)
	stage(6)
	ask('Move installation SD to SAME camera, keep camera OFF, press Enter.')
	with (work/'uart.log').open('ab') as log:
		u=UART(port,log)
		try:
			u.boot(); image_addr=u.profile(json.loads((work/'device.json').read_text())['variant']); info('Firmware RAM buffer: '+image_addr); u.probe(); u.readflash('0x80600000'); require(u.crc('0x80600000')==stock_crc,'Camera flash differs from preflight device; stopping' if skipbackup else 'Camera flash differs from backed-up device; stopping')
			u.cmd('mmc rescan'); u.cmd('fatls mmc 0:1',r'upg\.bin'); u.cmd('fatload mmc 0:1 '+image_addr+' upg.bin',r'8388608\s+bytes\s+read',120)
			require(u.crc(image_addr)==crc(data),'Camera RAM image CRC mismatch')
			# Test readback buffer before erasing, and confirm CRC did not change.
			u.cmd('mw.b 0x80600000 0xff 0x800000'); require(u.crc(image_addr)==crc(data),'RAM buffers overlap or image changed')
			confirm('Ready to erase camera WITHOUT A BACKUP. Type FLASH:' if skipbackup else 'Ready to erase camera '+mac+'. Type FLASH:','FLASH')
			status.write_text('FLASH IN PROGRESS - DO NOT POWER OFF\n')
			u.cmd('sf erase 0 0x800000',r'(?:8388608\s+bytes.*Erased:\s*OK|SF:.*erase.*OK)',240)
			u.cmd('sf write '+image_addr+' 0 0x800000',r'8388608\s+bytes.*Written:\s*OK',240)
			u.readflash('0x80600000'); require(u.crc('0x80600000')==crc(data),'Flash CRC mismatch')
			u.cmd('cmp.b 0x80600000 '+image_addr+' 0x800000',r'Total of 8388608 byte\(s\) were the same',180)
			status.write_text('flash verified; first boot not yet confirmed\n'); u.send(b'reset\r')
			print('Flash verified. Capturing first boot for 45 seconds.',flush=True)
			end=time.monotonic()+45
			while time.monotonic()<end: u.get()
		finally: u.close()
	stage(7)
	print('Connect to Thingino Wi-Fi and open http://172.16.0.1. '+('Use the physical label MAC in Settings > Network if desired; no MAC was archived.' if skipbackup else 'Restore label MAC '+mac+' in Settings > Network if desired.'))
	if yesno('Did Thingino boot successfully? [y/N]'): status.write_text('flash verified; first boot user confirmed\n')

p=argparse.ArgumentParser(description='Automated Tapo C100 UART/SD installer v4.20'); p.add_argument('--port',default='/dev/ttyUSB0'); p.add_argument('--verbose',action='store_true',help='Show raw UART responses'); modes=p.add_mutually_exclusive_group(); modes.add_argument('--skipbackup',action='store_true',help='Skip factory backup; still check hardware and flash CRC before preparing SD'); modes.add_argument('--recover-backup',metavar='PENDING_DIR',help='Recover an already-written backup without UART or flashing'); modes.add_argument('--resume-flash',metavar='RUN_DIR',help='Resume a verified archive using a freshly inserted disposable installation SD'); args=p.parse_args(); VERBOSE=args.verbose
try:
	private(ROOT)
	if args.recover_backup:
		subprocess.check_call(['sudo','-v']); one(args.port,args.recover_backup); sys.exit(0)
	require(os.path.exists(args.port),'Serial port missing: '+args.port)
	require(os.access(args.port,os.R_OK|os.W_OK),'Serial permission denied; add user to dialout and log out/in')
	subprocess.check_call(['sudo','-v'])
	if args.resume_flash:
		resume_flash(args.port,args.resume_flash); storage_summary('Flash verified; see first-boot confirmation above'); sys.exit(0)
	while True:
		one(args.port,skipbackup=args.skipbackup)
		storage_summary('Flash verified; see first-boot confirmation above')
		if not yesno('Process another camera? [y/N]'): break
except (Exception,KeyboardInterrupt) as e:
	print('\nSTOPPED: '+str(e)+'\nIf flash erase started, KEEP CAMERA POWERED and do not reset. Inspect status.txt and uart.log.',file=sys.stderr)
	storage_summary('Stopped: '+(str(e) or type(e).__name__))
	sys.exit(1)
PY
