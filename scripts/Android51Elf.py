"""Read the exact ELF class and machine of Android x86/x64 build inputs."""
import struct

import Linux51Security as s


def target(rid):
    s.require(rid in ('android-x64', 'android-x86'), 'Only Android x64/x86 emulators are measured here')
    x64 = rid == 'android-x64'
    return dict(rid=rid, abi='x86_64' if x64 else 'x86', api=35 if x64 else 29,
                elfClass=2 if x64 else 1, machine=62 if x64 else 3,
                compiler='x86_64-linux-android24-clang++' if x64 else 'i686-linux-android24-clang++',
                addressSpaceLimitBytes=(64 if x64 else 2)*1024**3,
                addressSpaceLimitKiB=(67108864 if x64 else 2097152))


def elf(raw, rid):
    spec = target(rid)
    minimum = 64 if spec['elfClass'] == 2 else 52
    s.require(len(raw) >= minimum and raw[:6] == b'\x7fELF'+bytes([spec['elfClass'], 1]),
              'Android ELF class/data differs from selected RID')
    kind, machine, version = struct.unpack_from('<HHI', raw, 16)
    s.require(machine == spec['machine'] and version == 1, 'Android ELF machine/version differs from selected RID')
    return kind


def sections(raw, rid):
    elf(raw, rid)
    x64 = target(rid)['elfClass'] == 2
    offset = struct.unpack_from('<Q' if x64 else '<I', raw, 40 if x64 else 32)[0]
    size, count, names_index = struct.unpack_from('<HHH', raw, 58 if x64 else 46)
    expected_size = 64 if x64 else 40
    s.require(size == expected_size and 0 < names_index < count and offset+size*count <= len(raw),
              'Invalid Android ELF section table')
    def section(index):
        return struct.unpack_from('<IIQQQQIIQQ' if x64 else '<IIIIIIIIII', raw, offset+index*size)
    names = section(names_index)
    s.require(names[1] == 3 and names[4]+names[5] <= len(raw), 'Invalid Android ELF section names')
    strings = raw[names[4]:names[4]+names[5]]
    result = {}
    for index in range(count):
        entry = section(index)
        end = strings.find(b'\0', entry[0])
        s.require(0 <= entry[0] <= end, 'Invalid Android ELF section name')
        name = strings[entry[0]:end].decode()
        if entry[1] != 8:
            s.require(entry[4]+entry[5] <= len(raw), 'Truncated Android ELF section')
            s.require(name not in result, 'Duplicate Android ELF section name')
            result[name] = raw[entry[4]:entry[4]+entry[5]]
    return result


def archive_objects(raw, rid):
    s.require(raw.startswith(b'!<arch>\n'), 'Expected actual GNU ar archive')
    at, names, result = 8, b'', {}
    while at < len(raw):
        header = raw[at:at+60]
        s.require(len(header) == 60 and header[-2:] == b'`\n', 'Invalid Android ar member')
        size, name = int(header[48:58]), header[:16].rstrip()
        member = raw[at+60:at+60+size]
        s.require(len(member) == size, 'Truncated Android ar member')
        if name == b'//':
            names = member
        elif name not in (b'/', b'/SYM64/'):
            if name.startswith(b'/'):
                start = int(name[1:])
                name = names[start:names.index(b'/\n', start)]
            else:
                name = name.rstrip(b'/')
            decoded = name.decode()
            s.require(decoded not in result and elf(member, rid) == 1, 'Duplicate or wrong-architecture Android archive object')
            result[decoded] = member
        at += 60+size+(size % 2)
    s.require(at == len(raw) and len(result) == 42, 'Expected 42 actual Android Protobuf objects')
    return result
