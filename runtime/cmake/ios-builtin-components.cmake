# Included by 30-cross-ios-vm.sh through CMAKE_PROJECT_INCLUDE.
#
# On iOS the VM's component libraries are linked into the app executable instead of
# being loaded as dylibs. Several components define a function with the same name, which
# was harmless while each was its own dylib but clashes in one executable. Each clash is
# resolved here with a compile definition on the component's own CMake target, so no
# source file changes. 40-link-ios-runtime.sh reports any clash that is left.
#
# 1. Entry points. The VM starts a component by looking up J9VMDllMain (and, for some,
#    JVM_OnLoad / JVM_OnUnload) in it. Every component's copy becomes
#    <library>_<name>. The lookup in omr/port/unix/omrsl.c (patch omr/0005) tries
#    "<library>_<name>" before the plain name, so the VM finds the right one.
#
# 2. Helpers that libjvm (jvm.c, j7vmi.c) defines and the VM or jclse define too: the
#    copies in libjvm are renamed, they are only used inside libjvm.
#
# 3. zlib: the VM's zlib copy has a private z_errmsg; the JDK's libzip has its own.
#
# 4. One source file compiled into two components (see below).

function(shukan_define target)
	if(NOT TARGET ${target})
		message(FATAL_ERROR "ios-builtin-components: no CMake target ${target}")
	endif()
	target_compile_definitions(${target} PRIVATE ${ARGN})
endfunction()

function(shukan_rename_clashing_symbols)
	# target:library, for every component that has a J9VMDllMain
	set(components
		j9gc:j9gc29
		j9gcchk:j9gcchk29
		j9dmp:j9dmp29
		j9trc:j9trc29
		j9vrb:j9vrb29
		j9vmchk:j9vmchk29
		j9jnichk:j9jnichk29
		j9jvmti:j9jvmti29
		j9shr:j9shr29
		jclse:jclse29
	)
	foreach(component IN LISTS components)
		string(REPLACE ":" ";" parts "${component}")
		list(GET parts 0 target)
		list(GET parts 1 library)
		shukan_define(${target}
			J9VMDllMain=${library}_J9VMDllMain
			JVM_OnLoad=${library}_JVM_OnLoad
			JVM_OnUnload=${library}_JVM_OnUnload)
	endforeach()

	shukan_define(jvm
		DestroyJavaVM=jvm_DestroyJavaVM
		throwNativeOOMError=jvm_throwNativeOOMError
		throwNewIndexOutOfBoundsException=jvm_throwNewIndexOutOfBoundsException
		throwNewInternalError=jvm_throwNewInternalError
		throwNewNullPointerException=jvm_throwNewNullPointerException)

	shukan_define(j9zlib z_errmsg=j9zlib_z_errmsg)

	# 4. vm/linearswalk.c is compiled into both the VM and the verbose component; give
	#    the verbose component's private copy its own names.
	shukan_define(j9vrb
		lswCleanup=j9vrb_lswCleanup
		lswFrameNew=j9vrb_lswFrameNew
		lswInitialize=j9vrb_lswInitialize
		lswPrintFrames=j9vrb_lswPrintFrames
		lswRecord=j9vrb_lswRecord
		lswRecordSlot=j9vrb_lswRecordSlot)
endfunction()

# Run once every target in the project exists.
cmake_language(DEFER DIRECTORY "${CMAKE_SOURCE_DIR}" CALL shukan_rename_clashing_symbols)
