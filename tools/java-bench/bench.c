//
//  bench.c
//  Shukan
//
//  A command-line program around the app's own Java glue (app/Shukan/ShukanJava.c), the natives and
//  the merged OpenJ9 runtime: it starts the VM exactly as the app does, sends the request lines of a
//  script to the host through the bridge and prints what each step cost. tools/java-bench/run.sh
//  builds it for the Simulator (`simctl spawn`), so the measured VM is the one the app links.
//
//  bench <jre> <jar folder> <extra class path or -> <work folder> <script>
//
//  Script lines: "label<TAB>count<TAB>kind<TAB>text". kind "call" sends text to Bridge.callUtf8;
//  "java" calls the static method Class.method(String), text being "Class method argument";
//  "sleep" waits count milliseconds. A label ending in "*" runs once and is not printed.
//
//  Output, tab separated: label, count, wall ms, CPU ms, million instructions, footprint MB after
//  the step, peak footprint MB so far, threads.
//

#include "../../app/Shukan/ShukanJava.h"

#include <dirent.h>
#include <mach/mach.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

/* libproc's call, which the iOS SDK has no header for. This program never ships. */
struct usage_v4 {
	uint8_t uuid[16];
	uint64_t user_time, system_time, pkg_idle_wkups, interrupt_wkups, pageins, wired_size, resident_size,
		phys_footprint, proc_start_abstime, proc_exit_abstime, child_user_time, child_system_time,
		child_pkg_idle_wkups, child_interrupt_wkups, child_pageins, child_elapsed_abstime,
		diskio_bytesread, diskio_byteswritten, cpu_time_qos[7], billed_system_time, serviced_system_time,
		logical_writes, lifetime_max_phys_footprint, instructions, cycles, billed_energy, serviced_energy,
		interval_max_phys_footprint, runnable_time;
};
extern int proc_pid_rusage(int pid, int flavor, void *buffer);

typedef struct { double wall, cpu, instructions, footprint, peak; } Sample;

static Sample sample(void)
{
	struct usage_v4 usage;
	struct rusage cpu;
	struct timespec now;
	Sample s;

	memset(&usage, 0, sizeof(usage));
	proc_pid_rusage(getpid(), 4, &usage);
	getrusage(RUSAGE_SELF, &cpu);
	clock_gettime(CLOCK_MONOTONIC, &now);
	s.wall = now.tv_sec * 1e3 + now.tv_nsec / 1e6;
	s.cpu = (cpu.ru_utime.tv_sec + cpu.ru_stime.tv_sec) * 1e3 + (cpu.ru_utime.tv_usec + cpu.ru_stime.tv_usec) / 1e3;
	s.instructions = usage.instructions / 1e6;
	s.footprint = usage.phys_footprint / 1048576.0;
	s.peak = usage.lifetime_max_phys_footprint / 1048576.0;
	return s;
}

static int threadCount(void)
{
	thread_act_array_t threads;
	mach_msg_type_number_t count = 0;

	if (KERN_SUCCESS != task_threads(mach_task_self(), &threads, &count)) return -1;
	for (mach_msg_type_number_t i = 0; i < count; i++) mach_port_deallocate(mach_task_self(), threads[i]);
	vm_deallocate(mach_task_self(), (vm_address_t)threads, count * sizeof(*threads));
	return (int)count;
}

static void report(const char *label, int count, Sample from)
{
	Sample to = sample();

	printf("%s\t%d\t%.1f\t%.1f\t%.1f\t%.1f\t%.1f\t%d\n", label, count, to.wall - from.wall, to.cpu - from.cpu,
	       to.instructions - from.instructions, to.footprint, to.peak, threadCount());
	fflush(stdout);
}

static int compareNames(const void *a, const void *b)
{
	return strcmp(*(char *const *)a, *(char *const *)b);
}

int main(int argc, char **argv)
{
	static char classPath[65536], line[1 << 20], text[4096], output[65536];
	char *names[256];
	int nameCount = 0;
	const char *verbose = getenv("BENCH_VERBOSE");

	if (argc != 6) {
		fprintf(stderr, "usage: bench <jre> <jar folder> <extra class path or -> <work folder> <script>\n");
		return 2;
	}
	Sample start = sample();
	/* The class path in the app's order (JavaRuntime.swift): extra, then the host's jars by name. */
	DIR *folder = opendir(argv[2]);
	struct dirent *entry;
	while ((NULL != folder) && (NULL != (entry = readdir(folder)))) {
		size_t length = strlen(entry->d_name);
		if ((length > 4) && (0 == strcmp(entry->d_name + length - 4, ".jar"))) names[nameCount++] = strdup(entry->d_name);
	}
	qsort(names, (size_t)nameCount, sizeof(*names), compareNames);
	if (0 != strcmp(argv[3], "-")) strcpy(classPath, argv[3]);
	for (int i = 0; i < nameCount; i++) {
		if (classPath[0]) strcat(classPath, ":");
		strcat(classPath, argv[2]);
		strcat(classPath, "/");
		strcat(classPath, names[i]);
	}
	printf("label\tcount\twall_ms\tcpu_ms\tminstr\tfootprint_mb\tpeak_mb\tthreads\n");
	int status = shukan_java_start(argv[1], classPath, argv[4], argv[4], text, sizeof(text));
	if ((0 != status) || verbose) fprintf(stderr, "%s", text);
	if (0 != status) return 1;
	report("vm-boot", 1, start);

	FILE *script = fopen(argv[5], "r");
	while ((NULL != script) && (NULL != fgets(line, sizeof(line), script))) {
		line[strcspn(line, "\n")] = '\0';
		if (('\0' == line[0]) || ('#' == line[0])) continue;
		char *cursor = line;
		char *label = strsep(&cursor, "\t"), *times = strsep(&cursor, "\t"), *kind = strsep(&cursor, "\t");
		int count = atoi(times), quiet = ('*' == label[strlen(label) - 1]);
		Sample from = sample();

		if (0 == strcmp(kind, "sleep")) {
			usleep((useconds_t)count * 1000);
		} else if (0 == strcmp(kind, "java")) {
			char *className = strsep(&cursor, " "), *method = strsep(&cursor, " ");
			for (int i = 0; i < count; i++) {
				if (0 != shukan_java_run_static(className, method, cursor ? cursor : "", output, sizeof(output))) {
					fprintf(stderr, "%s failed: %s\n", label, output);
					return 1;
				}
			}
			if (verbose) fprintf(stderr, "%s: %.300s\n", label, output);
		} else {
			for (int i = 0; i < count; i++) {
				char *response = NULL;
				int failed = shukan_java_call(cursor, 0, &response);
				if (failed || (NULL == response) || (NULL == strstr(response, "\"ok\":"))) {
					fprintf(stderr, "%s failed: %.600s\n", label, response ? response : "(null)");
					return 1;
				}
				if (verbose && (0 == i)) fprintf(stderr, "%s: %.300s\n", label, response);
				shukan_java_free(response);
			}
		}
		if (!quiet) report(label, count, from);
	}
	return 0;
}
