#!/usr/bin/env python3
"""Add Swift files living next to CoreContext.swift to the LinphoneApp target (no Xcode needed).
usage: scripts/add_swift_to_app.py Name.swift [...]"""
import hashlib, re, sys
P = 'LinphoneApp.xcodeproj/project.pbxproj'
s = open(P).read()
SOURCES_PHASE = 'D719ABAF2ABC67BF00B41C10'
CORE_REF = 'D719ABC82ABC6FD700B41C10 /* CoreContext.swift */'
def oid(seed):
    return hashlib.md5(seed.encode()).hexdigest()[:24].upper()
for name in sys.argv[1:]:
    if f'path = {name};' in s:
        print('already present', name); continue
    ref, bf = oid('ref' + name), oid('bf' + name)
    s = s.replace('/* Begin PBXBuildFile section */\n',
        f'/* Begin PBXBuildFile section */\n\t\t{bf} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {ref} /* {name} */; }};\n', 1)
    s = s.replace('/* Begin PBXFileReference section */\n',
        f'/* Begin PBXFileReference section */\n\t\t{ref} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {name}; sourceTree = "<group>"; }};\n', 1)
    # group: the children list holding CoreContext.swift
    i = s.index('\t\t\t\t' + CORE_REF + ',\n', s.index('/* Begin PBXGroup section */'))
    s = s[:i] + f'\t\t\t\t{ref} /* {name} */,\n' + s[i:]
    # sources phase of the app target
    j = s.index(f'{SOURCES_PHASE} /* Sources */ = {{')
    k = s.index('files = (\n', j) + len('files = (\n')
    s = s[:k] + f'\t\t\t\t{bf} /* {name} in Sources */,\n' + s[k:]
    print('added', name, ref, bf)
open(P, 'w').write(s)
