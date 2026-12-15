#define _POSIX_C_SOURCE 200809L
#define _XOPEN_SOURCE 700
#include <errno.h>
#include <dirent.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

#define CONSOLES 2
#define BUFFER_SIZE 4096

struct console {
	const char *path;
	int fd;
	int active;
	struct termios saved;
	int changed;
	pid_t suspended_group;
};

static struct console consoles[CONSOLES] = {
	{ "/dev/tty1", -1, 0, { 0 }, 0, 0 },
	{ "/dev/ttyS0", -1, 0, { 0 }, 0, 0 },
};

static pid_t foreground_group_for_tty(int fd)
{
	struct stat device;
	DIR *proc;
	struct dirent *entry;
	unsigned int tty_number;
	if (fstat(fd, &device) < 0) return 0;
	tty_number = (major(device.st_rdev) << 8) |
		(minor(device.st_rdev) & 0xff) | ((minor(device.st_rdev) & ~0xff) << 12);
	proc = opendir("/proc");
	if (!proc) return 0;
	while ((entry = readdir(proc))) {
		char path[64], line[4096], *fields, *save = NULL, *field;
		unsigned long process_id;
		long tty, foreground = 0;
		int index = 0;
		FILE *file;
		char *end;
		process_id = strtoul(entry->d_name, &end, 10);
		if (!*entry->d_name || *end) continue;
		snprintf(path, sizeof(path), "/proc/%lu/stat", process_id);
		file = fopen(path, "r");
		if (!file) continue;
		if (!fgets(line, sizeof(line), file)) {
			fclose(file);
			continue;
		}
		fclose(file);
		fields = strrchr(line, ')');
		if (!fields) continue;
		field = strtok_r(fields + 1, " ", &save);
		while (field) {
			if (index == 4) tty = strtol(field, NULL, 10);
			if (index == 5) {
				foreground = strtol(field, NULL, 10);
				break;
			}
			index++;
			field = strtok_r(NULL, " ", &save);
		}
		if (index == 5 && tty == (long)tty_number && foreground > 0) {
			closedir(proc);
			return (pid_t)foreground;
		}
	}
	closedir(proc);
	return 0;
}

static int write_all(int fd, const char *data, size_t size)
{
	while (size) {
		ssize_t count = write(fd, data, size);
		if (count < 0) {
			if (errno == EINTR) continue;
			return -1;
		}
		data += count;
		size -= (size_t)count;
	}
	return 0;
}

static int cmdline_has(const char *needle)
{
	FILE *file = fopen("/proc/cmdline", "r");
	char line[4096];
	int found = 0;
	if (!file) return 0;
	if (fgets(line, sizeof(line), file)) {
		char *word = strtok(line, " \t\r\n");
		while (word) {
			if (!strncmp(word, "console=", 8) &&
			    !strncmp(word + 8, needle, strlen(needle)) &&
			    (word[8 + strlen(needle)] == ',' || word[8 + strlen(needle)] == '\0')) {
				found = 1;
				break;
			}
			word = strtok(NULL, " \t\r\n");
		}
	}
	fclose(file);
	return found;
}

static int open_console(struct console *console)
{
	struct termios raw;
	console->fd = open(console->path, O_RDWR | O_NOCTTY | O_NONBLOCK);
	if (console->fd < 0) return -1;
	if (!strcmp(console->path, "/dev/tty1")) {
		pid_t foreground = foreground_group_for_tty(console->fd);
		if (foreground <= 0) {
			fprintf(stderr, "console-mux: could not identify the VGA shell process group.\n");
		} else if (foreground == getpgrp()) {
			fprintf(stderr, "console-mux: installer already owns the VGA foreground.\n");
		} else {
			if (kill(-foreground, SIGSTOP) == 0)
				console->suspended_group = foreground;
			else
				fprintf(stderr, "console-mux: could not suspend VGA foreground process group: %s\n",
				        strerror(errno));
			if (console->suspended_group > 0)
				fprintf(stderr, "console-mux: paused the VGA shell for installer input.\n");
		}
	}
	if (tcgetattr(console->fd, &console->saved) == 0) {
		raw = console->saved;
		raw.c_iflag &= (tcflag_t)~(IGNBRK | BRKINT | PARMRK | ISTRIP | INLCR | IGNCR | IXON);
		raw.c_iflag |= ICRNL;
		raw.c_oflag &= (tcflag_t)~OPOST;
		raw.c_lflag &= (tcflag_t)~(ECHO | ECHONL | ICANON | ISIG | IEXTEN);
		raw.c_cflag &= (tcflag_t)~(CSIZE | PARENB);
		raw.c_cflag |= CS8;
		raw.c_cc[VMIN] = 1;
		raw.c_cc[VTIME] = 0;
		if (tcsetattr(console->fd, TCSANOW, &raw) == 0) console->changed = 1;
	}
	return 0;
}

static void restore_consoles(void)
{
	for (int i = 0; i < CONSOLES; i++) {
		if (consoles[i].fd >= 0) {
			if (consoles[i].changed) tcsetattr(consoles[i].fd, TCSANOW, &consoles[i].saved);
			close(consoles[i].fd);
			consoles[i].fd = -1;
		}
		if (consoles[i].suspended_group > 0) {
			(void)kill(-consoles[i].suspended_group, SIGCONT);
			fprintf(stderr, "console-mux: resumed the VGA shell.\n");
			consoles[i].suspended_group = 0;
		}
	}
}

static void set_window_size(int master)
{
	struct winsize chosen = { .ws_row = 24, .ws_col = 80 };
	for (int i = 0; i < CONSOLES; i++) {
		struct winsize size;
		if (!consoles[i].active || ioctl(consoles[i].fd, TIOCGWINSZ, &size) < 0) continue;
		if (size.ws_row && size.ws_row < chosen.ws_row) chosen.ws_row = size.ws_row;
		if (size.ws_col && size.ws_col < chosen.ws_col) chosen.ws_col = size.ws_col;
	}
	(void)ioctl(master, TIOCSWINSZ, &chosen);
}

int main(int argc, char **argv)
{
	int master, slave, active = 0, status = 127;
	char *slave_name, buffer[BUFFER_SIZE];
	struct pollfd pollfds[CONSOLES + 1];
	pid_t child;
	if (argc < 2) {
		fprintf(stderr, "usage: console-mux command [arguments...]\n");
		return 2;
	}
	consoles[0].active = cmdline_has("tty0") || cmdline_has("tty1");
	consoles[1].active = cmdline_has("ttyS0");
	if (!consoles[0].active && !consoles[1].active) {
		const char *controlling = ttyname(STDIN_FILENO);
		if (controlling && !strcmp(controlling, consoles[0].path)) consoles[0].active = 1;
		else consoles[1].active = 1;
	}
	for (int i = 0; i < CONSOLES; i++) {
		if (!consoles[i].active) continue;
		if (open_console(&consoles[i]) == 0) active++;
		else consoles[i].active = 0;
	}
	if (!active) {
		fprintf(stderr, "console-mux: no active console could be opened\n");
		return 1;
	}
	master = posix_openpt(O_RDWR | O_NOCTTY);
	if (master < 0 || grantpt(master) < 0 || unlockpt(master) < 0 || !(slave_name = ptsname(master))) {
		perror("console-mux: allocate pseudo-terminal");
		if (master >= 0) close(master);
		restore_consoles();
		return 1;
	}
	slave = open(slave_name, O_RDWR | O_NOCTTY);
	if (slave < 0) {
		perror("console-mux: open pseudo-terminal slave");
		close(master);
		restore_consoles();
		return 1;
	}
	set_window_size(master);
	child = fork();
	if (child < 0) {
		perror("console-mux: fork");
		close(slave); close(master); restore_consoles();
		return 1;
	}
	if (child == 0) {
		close(master);
		if (setsid() < 0 || ioctl(slave, TIOCSCTTY, 0) < 0 ||
		    dup2(slave, STDIN_FILENO) < 0 || dup2(slave, STDOUT_FILENO) < 0 ||
		    dup2(slave, STDERR_FILENO) < 0) _exit(126);
		if (slave > STDERR_FILENO) close(slave);
		setenv("TERM", "vt100", 1);
		setenv("LINES", "24", 1);
		setenv("COLUMNS", "80", 1);
		execvp(argv[1], &argv[1]);
		perror("console-mux: execute child");
		_exit(127);
	}
	close(slave);
	pollfds[0].fd = master;
	pollfds[0].events = POLLIN;
	for (int i = 0; i < CONSOLES; i++) {
		pollfds[i + 1].fd = consoles[i].active ? consoles[i].fd : -1;
		pollfds[i + 1].events = POLLIN;
	}
	for (;;) {
		int ready = poll(pollfds, CONSOLES + 1, 100);
		if (ready < 0 && errno != EINTR) break;
		if (pollfds[0].revents & POLLIN) {
			ssize_t count = read(master, buffer, sizeof(buffer));
			if (count <= 0) break;
			for (int i = 0; i < CONSOLES; i++)
				if (consoles[i].active && write_all(consoles[i].fd, buffer, (size_t)count) < 0)
					consoles[i].active = 0;
			if (!consoles[0].active && !consoles[1].active) {
				(void)kill(child, SIGHUP);
				break;
			}
		}
		for (int i = 0; i < CONSOLES; i++) {
			if (consoles[i].active && (pollfds[i + 1].revents & POLLIN)) {
				ssize_t count = read(consoles[i].fd, buffer, sizeof(buffer));
				if (count > 0 && write_all(master, buffer, (size_t)count) < 0) goto done;
			}
		}
		if (pollfds[0].revents & (POLLHUP | POLLERR)) break;
	}
done:
	(void)waitpid(child, &status, 0);
	close(master);
	restore_consoles();
	return WIFEXITED(status) ? WEXITSTATUS(status) : 128;
}
