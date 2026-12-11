package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"strings"

	"charm.land/bubbles/v2/list"
	"charm.land/bubbles/v2/spinner"
	"charm.land/bubbles/v2/textinput"
	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
)

var docStyle = lipgloss.NewStyle().Margin(1, 2)

type MangasResponse struct {
	Data []Manga `json:"data"`
}

type Manga struct {
	ID         string `json:"id"`
	Attributes struct {
		Title struct {
			En   string `json:"en"`
			Es   string `json:"es"`
			JaRo string `json:"ja-ro"`
		} `json:"title"`
		AltTitles []struct {
			En string `json:"en"`
			Es string `json:"es"`
			Ja string `json:"ja"`
		} `json:"altTitles"`
		Status string `json:"status"`
	} `json:"attributes"`
}

// CHAPTERS
type FeedResponse struct {
	Result string    `json:"result"`
	Data   []Chapter `json:"data"`
	Limit  uint32    `json:"limit"`
	Offset uint32    `json:"offset"`
	Total  uint32    `json:"total"`
}

type Chapter struct {
	ID         string            `json:"id"`
	MangaTitle string            `json:"mangaTitle"`
	Attributes ChapterAttributes `json:"attributes"`
}

type ChapterAttributes struct {
	Volume             *string `json:"volume,omitempty"`
	Chapter            *string `json:"chapter,omitempty"`
	Title              *string `json:"title,omitempty"`
	TranslatedLanguage string  `json:"translatedLanguage"`
	Pages              uint32  `json:"pages"`
	ExternalURL        *string `json:"externalUrl,omitempty"`
}

func (m Manga) DisplayTitle() string {
	if m.Attributes.Title.Es != "" {
		return m.Attributes.Title.Es
	}
	if m.Attributes.Title.En != "" {
		return m.Attributes.Title.En
	}
	if m.Attributes.Title.JaRo != "" {
		return m.Attributes.Title.JaRo
	}
	for _, alt := range m.Attributes.AltTitles {
		if alt.Es != "" {
			return alt.Es
		}
		if alt.En != "" {
			return alt.En
		}
	}
	return m.ID
}

func (c Chapter) Title() string {
	if c.Attributes.Title != nil {
		return *c.Attributes.Title
	} else {
		return c.MangaTitle
	}
}

func (c Chapter) Description() string {
	var b strings.Builder
	if c.Attributes.Volume != nil {
		b.WriteString("Volume: " + *c.Attributes.Volume)
	}

	if c.Attributes.Chapter != nil {
		b.WriteString(" # Chapter: " + *c.Attributes.Chapter)
	}

	return b.String()
}

func (c Chapter) FilterValue() string { return *c.Attributes.Title }

type searchResultMsg struct {
	mangas []Manga
	err    error
}

type fetchChaptersMsg struct {
	chapters FeedResponse
	err      error
}

type openMangaZathura struct{ err error }

type model struct {
	zigBin string
	// components
	input   textinput.Model
	spinner spinner.Model
	list    list.Model

	// data
	results     []Manga
	chapters    []Chapter
	mangaTitle  string
	cursor      int
	loading     bool
	progressMsg string
	err         error
	selected    string
}

type progressLineMsg struct {
	line string
	ch   chan string
}

func initModel(zigBinPath string) model {
	ti := textinput.New()
	ti.Placeholder = "Search Manga...(Enter)"
	ti.Focus()
	ti.CharLimit = 100
	ti.SetWidth(50)
	l := list.New([]list.Item{}, list.NewDefaultDelegate(), 0, 0)
	l.Title = "Chapters"
	l.SetShowHelp(true)

	// Spinner
	s := spinner.New()
	s.Spinner = spinner.Points
	s.Style = lipgloss.NewStyle().Foreground(lipgloss.Color("205"))

	return model{
		zigBin:  zigBinPath,
		spinner: s,
		input:   ti,
		list:    l,
	}
}

func (m model) Init() tea.Cmd {
	return textinput.Blink
}

func searchZigCmd(binPath, query string) tea.Cmd {
	return func() tea.Msg {
		cmd := exec.Command(binPath, "search", "-query", query)
		var stdout, stderr bytes.Buffer
		cmd.Stdout = &stdout
		cmd.Stderr = &stderr

		if err := cmd.Run(); err != nil {
			return searchResultMsg{err: fmt.Errorf("zig error: %v (%s)", err, strings.TrimSpace(stderr.String()))}
		}

		var resp MangasResponse
		if err := json.Unmarshal(stdout.Bytes(), &resp); err != nil {
			return searchResultMsg{err: fmt.Errorf("json invalid from core: %v", err)}
		}

		return searchResultMsg{mangas: resp.Data}
	}
}

func fetchChaptersZigCmd(binPath, query string) tea.Cmd {
	return func() tea.Msg {
		cmd := exec.Command(binPath, "fetch", "-query", query)
		var stdout, stderr bytes.Buffer
		cmd.Stdout = &stdout
		cmd.Stderr = &stderr

		if err := cmd.Run(); err != nil {
			return fetchChaptersMsg{err: fmt.Errorf("zig error: %v (%s)", err, strings.TrimSpace(stderr.String()))}
		}

		var resp FeedResponse
		if err := json.Unmarshal(stdout.Bytes(), &resp); err != nil {
			return fetchChaptersMsg{err: fmt.Errorf("json invalid from core: %v", err)}
		}

		return fetchChaptersMsg{chapters: resp}
	}
}

func startOpenZigCmd(binPath, chId string) tea.Cmd {
	return func() tea.Msg {
		cmd := exec.Command(binPath, "open", "-ch-id", chId)

		stdout, err := cmd.StdoutPipe()
		if err != nil {
			return openMangaZathura{err: err}
		}

		var stderr bytes.Buffer
		cmd.Stderr = &stderr

		if err := cmd.Start(); err != nil {
			return openMangaZathura{err: err}
		}

		ch := make(chan string)

		go func() {
			defer close(ch)
			scanner := bufio.NewScanner(stdout)

			for scanner.Scan() {
				ch <- scanner.Text()
			}
			if err := cmd.Wait(); err != nil {
				ch <- fmt.Sprintf("ERROR: %v (%s)", err, strings.TrimSpace(stderr.String()))
			}
		}()

		return waitForProgress(ch)()
	}
}

func waitForProgress(ch chan string) tea.Cmd {
	return func() tea.Msg {
		line, ok := <-ch
		if !ok {
			return openMangaZathura{err: nil}
		}
		if strings.HasPrefix(line, "ERROR:") {
			return openMangaZathura{err: fmt.Errorf("%s", line)}
		}
		return progressLineMsg{line: line, ch: ch}
	}
}

func (m model) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	var cmd tea.Cmd

	switch msg := msg.(type) {
	case spinner.TickMsg:
		if m.loading {
			m.spinner, cmd = m.spinner.Update(msg)
			return m, cmd
		}
		return m, nil

	case tea.WindowSizeMsg:
		h, v := docStyle.GetFrameSize()
		m.list.SetSize(msg.Width-h, msg.Height-v)

	case tea.KeyPressMsg:
		switch msg.String() {
		case "ctrl+c", "esc", "q":
			if m.list.FilterState() != list.Filtering {
				return m, tea.Quit
			}

		case "enter":
			if m.input.Focused() && strings.TrimSpace(m.input.Value()) != "" {
				m.loading = true
				m.err = nil
				m.results = nil
				m.chapters = nil
				m.cursor = 0
				m.input.Blur()
				return m, tea.Batch(
					m.spinner.Tick,
					searchZigCmd(m.zigBin, strings.TrimSpace(m.input.Value())),
				)
			}

			// in list result and selected manga
			if !m.input.Focused() && len(m.results) > 0 {
				idManga := m.results[m.cursor].ID
				titleManga := m.results[m.cursor].DisplayTitle()
				m.selected = fmt.Sprintf("Selected: %s (%s)", m.results[m.cursor].DisplayTitle(), idManga)
				m.loading = true
				m.err = nil
				m.results = nil
				m.chapters = nil
				m.mangaTitle = titleManga
				m.cursor = 0
				m.input.Blur()
				return m, tea.Batch(
					m.spinner.Tick,
					fetchChaptersZigCmd(m.zigBin, idManga),
				)
			}

			if !m.input.Focused() && len(m.chapters) > 0 {
				i, ok := m.list.SelectedItem().(Chapter)
				if ok {
					m.loading = true
					m.progressMsg = "Init..."
					return m, tea.Batch(
						m.spinner.Tick,
						startOpenZigCmd(m.zigBin, i.ID),
					)
				}
				return m, nil
			}

		case "up":
			if !m.input.Focused() && len(m.results) > 0 && m.cursor > 0 {
				m.cursor--
			}

		case "down":
			if !m.input.Focused() && len(m.results) > 0 && m.cursor < len(m.results)-1 {
				m.cursor++
			}
		}

		if !m.input.Focused() && len(m.chapters) == 0 && msg.String() == "/" {
			m.input.SetValue("")
			m.input.Focus()
			return m, textinput.Blink
		}
	case searchResultMsg:
		m.loading = false
		if msg.err != nil {
			m.err = msg.err
			m.input.Focus()
			return m, nil
		}
		m.results = msg.mangas
		if len(m.results) == 0 {
			m.input.Focus()
		}
		return m, nil
	case fetchChaptersMsg:
		m.loading = false
		if msg.err != nil {
			m.err = msg.err
			m.input.Focus()
			return m, nil
		}

		m.chapters = msg.chapters.Data
		items := make([]list.Item, len(m.chapters))
		for i, ch := range m.chapters {
			ch.MangaTitle = m.mangaTitle
			items[i] = ch
		}

		cmd = m.list.SetItems(items)
		return m, cmd

	case progressLineMsg:
		m.progressMsg = msg.line
		return m, waitForProgress(msg.ch)

	case openMangaZathura:
		m.loading = false
		m.progressMsg = ""
		if msg.err != nil {
			m.err = msg.err
		}
		return m, nil
	}

	if m.input.Focused() {
		m.input, cmd = m.input.Update(msg)
		return m, cmd
	}

	if len(m.chapters) > 0 {
		m.list, cmd = m.list.Update(msg)
		return m, cmd
	}
	return m, nil
}

var (
	selectedStyle = lipgloss.NewStyle().Foreground(lipgloss.Color("205")).Bold(true)
	dimStyle      = lipgloss.NewStyle().Foreground(lipgloss.Color("241"))
	errStyle      = lipgloss.NewStyle().Foreground(lipgloss.Color("196"))
)

func (m model) View() tea.View {
	var b strings.Builder
	v := tea.NewView("")
	v.AltScreen = true

	if m.input.Focused() || len(m.results) == 0 {
		b.WriteString(m.input.View() + "\n\n")
	} else {
		b.WriteString("\n\n")
	}

	if m.loading {
		fmt.Fprintf(&b, "Loading results...%s \n", m.spinner.View())
		if m.progressMsg != "" {
			fmt.Fprintf(&b, "		%s\n", m.progressMsg)
		}
		v.SetContent(b.String())
		return v
	}

	if m.err != nil {
		b.WriteString(errStyle.Render(m.err.Error()))
		b.WriteByte('\n')
		v.SetContent(b.String())
		v.AltScreen = true
		return v
	}

	for i, manga := range m.results {
		cursor := " "
		title := manga.DisplayTitle()
		status := dimStyle.Render("[", manga.Attributes.Status+"]")

		if m.cursor == i && !m.input.Focused() {
			cursor = "> "
			title = selectedStyle.Render(title)
		}
		fmt.Fprintf(&b, "%s%s %s\n", cursor, title, status)
	}

	if m.selected != "" {
		b.WriteByte('\n')
		b.WriteString(selectedStyle.Render(m.selected))
		b.WriteByte('\n')
	}

	if len(m.chapters) > 0 {
		b.Reset()
		v.SetContent(docStyle.Render(m.list.View()))
		return v
	}

	b.WriteString(dimStyle.Render("\n[Enter] Search/Selected • [↑/↓] Browse • [/] New Search • [Esc] Exit\n"))
	v.SetContent(b.String())
	return v
}

func main() {
	zigBin := "../core/zig-out/bin/zmanga_cli"

	if len(os.Args) > 1 {
		zigBin = os.Args[1]
	}

	p := tea.NewProgram(initModel(zigBin))

	if _, err := p.Run(); err != nil {
		fmt.Fprintf(os.Stderr, "Run error TUI: %v\n", err)
		os.Exit(1)
	}
}
