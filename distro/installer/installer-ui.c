#define _POSIX_C_SOURCE 200809L
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <ncurses.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#ifndef KERNDD_RELEASE
#define KERNDD_RELEASE "development"
#endif

#define MAX_DISKS 64
#define FIELD 128

struct disk { char path[FIELD], model[FIELD], detail[FIELD], label[FIELD * 4]; };
static struct disk disks[MAX_DISKS];
static size_t disk_count;
static char hostname[FIELD] = "kerndd", username[FIELD] = "user";
static char timezone[FIELD] = "UTC", keyboard[FIELD] = "us";
static char root_password[FIELD], user_password[FIELD], selected_disk[FIELD];
static int offline;

static void read_text(const char *path, char *out, size_t size, const char *fallback)
{
    FILE *f = fopen(path, "r");
    if (!f) { snprintf(out, size, "%s", fallback); return; }
    if (!fgets(out, (int)size, f)) snprintf(out, size, "%s", fallback);
    fclose(f);
    out[strcspn(out, "\r\n")] = '\0';
}

static int excluded(const char *name)
{
    return !strncmp(name, "loop", 4) || !strncmp(name, "ram", 3) ||
           !strncmp(name, "sr", 2) || !strncmp(name, "zram", 4) ||
           !strncmp(name, "dm-", 3);
}

static void scan_disks(void)
{
    DIR *dir = opendir("/sys/block");
    struct dirent *entry;
    disk_count = 0;
    if (!dir) return;
    while ((entry = readdir(dir)) && disk_count < MAX_DISKS) {
        struct disk *d;
        char path[FIELD * 4], model[FIELD], sectors_text[FIELD];
        unsigned long long sectors = 0;
        int has_partition = 0;
        struct stat st;
        if (entry->d_name[0] == '.' || excluded(entry->d_name)) continue;
        if (strlen(entry->d_name) >= FIELD - 6) continue;
        snprintf(path, sizeof(path), "/dev/%s", entry->d_name);
        if (stat(path, &st) || !S_ISBLK(st.st_mode)) continue;
        d = &disks[disk_count];
        snprintf(d->path, sizeof(d->path), "/dev/%.*s", FIELD - 6, entry->d_name);
        snprintf(path, sizeof(path), "/sys/block/%s/device/model", entry->d_name);
        read_text(path, model, sizeof(model), "unknown model");
        snprintf(d->model, sizeof(d->model), "%s", model);
        snprintf(path, sizeof(path), "/sys/block/%s/size", entry->d_name);
        read_text(path, sectors_text, sizeof(sectors_text), "0");
        sectors = strtoull(sectors_text, NULL, 10);
        snprintf(d->detail, sizeof(d->detail), "%llu MiB; partitions:", sectors / 2048);
        {
            DIR *parts;
            struct dirent *part;
            char base[NAME_MAX + 1];
            snprintf(base, sizeof(base), "%s", entry->d_name);
            snprintf(path, sizeof(path), "/sys/block/%s", base);
            parts = opendir(path);
            if (parts) {
                while ((part = readdir(parts))) {
                    char check[FIELD * 4], value[FIELD];
                    if (strncmp(part->d_name, base, strlen(base)) || !part->d_name[strlen(base)]) continue;
                    snprintf(check, sizeof(check), "/sys/block/%.*s/%.*s/partition",
                             FIELD - 1, base, FIELD - 1, part->d_name);
                    if (access(check, R_OK)) continue;
                    snprintf(value, sizeof(value), " %.*s", FIELD - 2, part->d_name);
                    if (strlen(d->detail) + strlen(value) + 1 < sizeof(d->detail)) {
                        strcat(d->detail, value);
                        has_partition = 1;
                    }
                }
                closedir(parts);
            }
        }
        if (!has_partition) strncat(d->detail, " none", sizeof(d->detail) - strlen(d->detail) - 1);
        disk_count++;
    }
    closedir(dir);
}

static void logo(void)
{
    FILE *f = fopen("/etc/kerndd.txt", "r");
    char line[256];
    int row = 2;
    if (!f) return;
    while (fgets(line, sizeof(line), f)) {
        line[strcspn(line, "\r\n")] = '\0';
        if (row < LINES - 2) mvaddnstr(row++, 2, line, COLS - 4);
    }
    fclose(f);
}

static void frame(const char *title, const char *hint)
{
    int rows, cols;
    getmaxyx(stdscr, rows, cols);
    erase();
    attron(A_BOLD);
    mvaddstr(0, 2, "kerndd " KERNDD_RELEASE " installer");
    attroff(A_BOLD);
    mvhline(1, 0, ACS_HLINE, cols);
    mvaddstr(3, 2, title);
    if (hint) mvaddnstr(rows - 2, 2, hint, cols - 4);
    refresh();
}

static int choose(const char *title, const char *const *items, size_t count,
                  size_t initial, const char *hint)
{
    size_t selected = initial, offset = 0;
    int ch, rows, cols;
    while (1) {
        frame(title, hint);
        getmaxyx(stdscr, rows, cols);
        if (selected < offset) offset = selected;
        if (selected >= offset + (size_t)(rows > 8 ? rows - 7 : 1))
            offset = selected - (size_t)(rows > 8 ? rows - 8 : 0);
        for (size_t i = offset; i < count && i < offset + (size_t)(rows > 8 ? rows - 7 : 1); i++) {
            if (i == selected) attron(A_REVERSE);
            mvaddnstr(5 + (int)(i - offset), 4, items[i], cols - 8);
            if (i == selected) attroff(A_REVERSE);
        }
        refresh();
        ch = getch();
        if (ch == KEY_UP && selected) selected--;
        else if (ch == KEY_DOWN && selected + 1 < count) selected++;
        else if (ch == '\n' || ch == KEY_ENTER) return (int)selected;
        else if (ch == 27) return -1;
    }
}

static int input(const char *label, char *value, int secret)
{
    int ch, pos = 0, rows, cols, editing = 0;
    size_t len = strlen(value);
    getmaxyx(stdscr, rows, cols);
    (void)rows;
    frame("System configuration", "Enter accepts a value; Escape cancels this field.");
    mvaddstr(6, 3, label);
    mvaddstr(8, 3, "> ");
    if (!secret) addnstr(value, cols - 8);
    else for (size_t i = 0; i < len; i++) addch('*');
    move(8, (int)(5 + (secret ? len : strlen(value))));
    refresh();
    pos = (int)len;
    while ((ch = getch()) != '\n' && ch != KEY_ENTER) {
        if (ch == 27) return 0;
        if (ch == KEY_LEFT || ch == 2) { if (pos > 0) pos--; editing = 1; }
        else if (ch == KEY_RIGHT || ch == 6) { if ((size_t)pos < len) pos++; editing = 1; }
        else if (ch == KEY_HOME || ch == 1) { pos = 0; editing = 1; }
        else if (ch == KEY_END || ch == 5) { pos = (int)len; editing = 1; }
        else if (ch == KEY_BACKSPACE || ch == 127 || ch == 8) {
            if (!editing) { value[0] = '\0'; pos = 0; len = 0; editing = 1; }
            else if (pos > 0) {
                memmove(value + pos - 1, value + pos, len - (size_t)pos + 1);
                pos--; len--;
            }
        } else if (ch == KEY_DC) {
            editing = 1;
            if ((size_t)pos < len) { memmove(value + pos, value + pos + 1, len - (size_t)pos); len--; }
        } else if (ch >= 32 && ch < 127 && pos < FIELD - 1 && (!secret || ch != ':')) {
            if (!editing) { value[0] = '\0'; pos = 0; len = 0; editing = 1; }
            memmove(value + pos + 1, value + pos, len - (size_t)pos + 1);
            value[pos++] = (char)ch; len++;
        }
        mvhline(8, 5, ' ', cols - 8);
        for (size_t i = 0; i < len && (int)i < cols - 8; i++) mvaddch(8, 5 + (int)i, secret ? '*' : value[i]);
        move(8, 5 + pos);
        refresh();
    }
    return 1;
}

static int valid_identity(void)
{
    size_t n = strlen(hostname);
    if (!n || n > 63 || hostname[0] == '-' || hostname[n - 1] == '-') return 0;
    for (size_t i = 0; i < n; i++) if (!isalnum((unsigned char)hostname[i]) && hostname[i] != '-') return 0;
    n = strlen(username);
    if (!n || n > 31 || !(islower((unsigned char)username[0]) || username[0] == '_')) return 0;
    for (size_t i = 1; i < n; i++) if (!islower((unsigned char)username[i]) && !isdigit((unsigned char)username[i]) && username[i] != '_' && username[i] != '-') return 0;
    return !strcmp(keyboard, "us") && strlen(timezone) < FIELD - 1;
}

static int save_config(void)
{
    int fd = open("/run/kerndd-installer.conf", O_WRONLY | O_CREAT | O_TRUNC, 0600);
    FILE *f;
    if (fd < 0) return -1;
    if (fchmod(fd, 0600)) { close(fd); return -1; }
    f = fdopen(fd, "w");
    if (!f) { close(fd); return -1; }
    if (fprintf(f, "%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n",
        selected_disk, hostname, username, timezone, keyboard,
        root_password, user_password, offline ? "offline" : "dhcp") < 0) {
        fclose(f); unlink("/run/kerndd-installer.conf"); return -1;
    }
    if (fclose(f)) { unlink("/run/kerndd-installer.conf"); return -1; }
    return 0;
}

static int run_backend(const char *script)
{
    int pipefd[2], status;
    pid_t pid;
    char text[256], line[512];
    size_t used = 0;
    int row = 5;
	unsigned spinner = 0;
    ssize_t count;
	struct pollfd output;
    if (pipe(pipefd)) return -1;
    pid = fork();
    if (pid < 0) { close(pipefd[0]); close(pipefd[1]); return -1; }
    if (!pid) {
        close(pipefd[0]); dup2(pipefd[1], STDOUT_FILENO); dup2(pipefd[1], STDERR_FILENO); close(pipefd[1]);
        setenv("KERNDD_INSTALL_CONFIG", "/run/kerndd-installer.conf", 1);
        setenv("KERNDD_INSTALLER_BACKEND", "1", 1);
        execl(script, script, (char *)NULL);
        _exit(127);
    }
    close(pipefd[1]);
    frame("Installing kerndd", "Installation output; do not power off the system.");
    scrollok(stdscr, TRUE);
	output.fd = pipefd[0];
	output.events = POLLIN | POLLHUP;
	while (1) {
		int ready = poll(&output, 1, 200);
		if (ready < 0 && errno == EINTR) continue;
		if (ready < 0) break;
		if (!ready) {
			static const char activity[] = "|/-\\";
			mvprintw(LINES - 2, 2, "Installation active %c", activity[spinner++ % 4]);
			clrtoeol();
			refresh();
			continue;
		}
		count = read(pipefd[0], text, sizeof(text));
		if (count <= 0) break;
        for (ssize_t i = 0; i < count; i++) {
            if (used + 1 < sizeof(line)) line[used++] = text[i];
            if (text[i] == '\n') {
                line[used] = '\0';
                if (row >= LINES - 4) { scrl(1); row = LINES - 5; }
                mvaddnstr(row++, 2, line, COLS - 4);
                used = 0;
				mvprintw(LINES - 2, 2, "Installation active %c", "|/-\\"[spinner++ % 4]);
				clrtoeol();
                refresh();
            }
        }
    }
    if (used) { line[used] = '\0'; mvaddnstr(row, 2, line, COLS - 4); }
    close(pipefd[0]);
    if (waitpid(pid, &status, 0) < 0) return -1;
    return WIFEXITED(status) ? WEXITSTATUS(status) : 128;
}

int main(int argc, char **argv)
{
    char **items;
    int selected, rc;
    const char *script = argc > 1 ? argv[1] : "/usr/sbin/installer";
    if (!isatty(STDIN_FILENO) || !isatty(STDOUT_FILENO) || !getenv("TERM") || !*getenv("TERM")) {
        setenv("KERNDD_INSTALLER_PLAIN", "1", 1); execl(script, script, (char *)NULL); return 127;
    }
    {
        const char *term = getenv("TERM");
        if (strcmp(term, "linux") && strcmp(term, "vt100") &&
            strcmp(term, "xterm") && strcmp(term, "xterm-256color"))
            setenv("TERM", "vt100", 1);
    }
    if (!initscr()) { setenv("KERNDD_INSTALLER_PLAIN", "1", 1); execl(script, script, (char *)NULL); return 127; }
    cbreak(); noecho(); keypad(stdscr, TRUE); curs_set(0);
    set_escdelay(40);
    if (has_colors()) start_color();
welcome:
    frame("Welcome", "Arrow keys navigate, Enter selects, Escape exits the installer.");
    logo();
    mvaddstr(LINES - 3, 2, "Offline GPT/ext4 install with BIOS and UEFI boot support.");
    refresh();
    while ((selected = getch()) != '\n' && selected != KEY_ENTER) {
        if (selected == 27 || selected == KEY_F(10)) { endwin(); return 1; }
    }

choose_disk:
    scan_disks();
    if (!disk_count) { frame("No installable disks", "Connect a supported disk and restart the installer."); getch(); endwin(); return 1; }
    items = calloc(disk_count, sizeof(*items));
    if (!items) { endwin(); return 1; }
    for (size_t i = 0; i < disk_count; i++) {
        snprintf(disks[i].label, sizeof(disks[i].label), "%.*s  %.*s  %.*s",
                 FIELD - 1, disks[i].path, FIELD - 1, disks[i].model,
                 FIELD - 1,
                 disks[i].detail);
        items[i] = disks[i].label;
    }
    selected = choose("Select installation disk", (const char *const *)items, disk_count, 0,
                      "Existing partitions are retained only as display information; install erases the full disk.");
    free(items);
    if (selected < 0) goto welcome;
    snprintf(selected_disk, sizeof(selected_disk), "%s", disks[selected].path);

    if (!input("Hostname", hostname, 0) || !input("Primary username", username, 0) ||
        !input("Timezone (POSIX TZ; default UTC)", timezone, 0) || !input("Keyboard layout (US only)", keyboard, 0)) goto choose_disk;
    if (!input("Root password", root_password, 1)) goto choose_disk;
    {
        char confirm[FIELD] = "";
        if (!input("Confirm root password", confirm, 1) || strcmp(confirm, root_password)) {
            frame("Password mismatch", "Root password confirmation did not match."); getch(); goto choose_disk;
        }
    }
    if (!input("User password", user_password, 1)) goto choose_disk;
    {
        char confirm[FIELD] = "";
        if (!input("Confirm user password", confirm, 1) || strcmp(confirm, user_password)) {
            frame("Password mismatch", "User password confirmation did not match."); getch(); goto choose_disk;
        }
    }
    if (!valid_identity() || !root_password[0] || !user_password[0]) {
        frame("Invalid configuration", "Check hostname, username, timezone, keyboard, and non-empty passwords."); getch(); endwin(); return 1;
    }
    {
        const char *network[] = { "Use DHCP on the installed system", "Continue offline" };
        selected = choose("Network configuration",
                          network, 2, 0,
                          "DHCP is configured after installation; choose offline to disable it.");
        if (selected < 0) goto choose_disk;
        offline = selected == 1;
    }
    {
        char summary[FIELD * 6];
        const char *confirm[] = { "Cancel", "Erase disk and install" };
        snprintf(summary, sizeof(summary), "Disk: %.*s | Host: %.*s | User: %.*s | TZ: %.*s | Network: %s",
                 FIELD - 1, selected_disk, FIELD - 1, hostname, FIELD - 1, username,
                 FIELD - 1, timezone, offline ? "offline" : "DHCP");
        selected = choose(summary, confirm, 2, 0, "Selecting install begins destructive writes to the entire disk.");
        if (selected != 1) goto choose_disk;
        frame("Final destructive confirmation", "Type the exact text shown to authorize repartitioning.");
        mvprintw(6, 3, "Type ERASE %s:", selected_disk); refresh();
        { char typed[FIELD] = ""; echo(); curs_set(1); move(7, 3); getnstr(typed, FIELD - 1); noecho(); curs_set(0);
          char expected[FIELD * 2]; snprintf(expected, sizeof(expected), "ERASE %s", selected_disk);
          if (strcmp(typed, expected)) { frame("Cancelled", "Confirmation did not match; returning to disk selection."); getch(); goto choose_disk; }
        }
    }
    if (save_config()) { frame("Configuration error", "Could not safely write temporary installer configuration."); getch(); endwin(); return 1; }
    rc = run_backend(script);
    unlink("/run/kerndd-installer.conf");
    memset(root_password, 0, sizeof(root_password)); memset(user_password, 0, sizeof(user_password));
    if (rc == 0) frame("Installation complete", "Remove the ISO and reboot into kerndd. Press Enter to exit.");
    else frame("Installation failed", "The installer returned an error. Review the output; the disk may be incomplete.");
    { int ch; do { ch = getch(); } while (ch != '\n' && ch != KEY_ENTER); }
    endwin();
    return rc;
}
