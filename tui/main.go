package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"strings"

	"charm.land/bubbles/v2/spinner"
	"charm.land/bubbles/v2/textinput"
	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
)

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

func (c Chapter) DisplayDescription() string {
	var description strings.Builder

	if c.Attributes.Volume != nil {
		description.WriteString("Volumne: " + *c.Attributes.Volume + "\n")
	}

	if c.Attributes.Title != nil {
		description.WriteString(*c.Attributes.Title)
	}
	if c.Attributes.Chapter != nil {
		description.WriteString("Chapter: " + *c.Attributes.Chapter)
	}
	return description.String()
}

type searchResultMsg struct {
	mangas []Manga
	err    error
}

type fetchChaptersMsg struct {
	chapters FeedResponse
	err      error
}

type model struct {
	zigBin   string
	input    textinput.Model
	spinner  spinner.Model
	results  []Manga
	chapters []Chapter
	cursor   int
	loading  bool
	err      error
	selected string
}

func initModel(zigBinPath string) model {
	ti := textinput.New()
	ti.Placeholder = "Search Manga...(Enter)"
	ti.Focus()
	ti.CharLimit = 100
	ti.SetWidth(50)

	// Spinner
	s := spinner.New()
	s.Spinner = spinner.Points
	s.Style = lipgloss.NewStyle().Foreground(lipgloss.Color("205"))

	return model{
		zigBin:  zigBinPath,
		spinner: s,
		input:   ti,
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

func (m model) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	var cmd tea.Cmd

	switch msg := msg.(type) {
	case spinner.TickMsg:
		if m.loading {
			m.spinner, cmd = m.spinner.Update(msg)
			return m, cmd
		}
		return m, nil

	case tea.KeyPressMsg:
		switch msg.String() {
		case "ctrl+c", "esc", "q":
			return m, tea.Quit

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
				m.selected = fmt.Sprintf("Selected: %s (%s)", m.results[m.cursor].DisplayTitle(), idManga)
				m.loading = true
				m.err = nil
				m.results = nil
				m.chapters = nil
				m.cursor = 0
				m.input.Blur()
				return m, tea.Batch(
					m.spinner.Tick,
					fetchChaptersZigCmd(m.zigBin, idManga),
				)
			}

		case "up":
			if !m.input.Focused() && m.cursor > 0 {
				m.cursor--
			}

		case "down":
			if m.results != nil {
				if !m.input.Focused() && m.cursor < len(m.results)-1 {
					m.cursor++
				}
			} else if m.chapters != nil {
				if !m.input.Focused() && m.cursor < len(m.chapters)-1 {
					m.cursor++
				}
			}
		}

		if !m.input.Focused() && msg.String() == "/" {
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
		m.chapters = msg.chapters.Data

		if msg.err != nil {
			m.err = msg.err
			m.input.Focus()
			return m, nil
		}

		return m, nil
	}

	if m.input.Focused() {
		m.input, cmd = m.input.Update(msg)
	}
	return m, cmd
}

var (
	selectedStyle = lipgloss.NewStyle().Foreground(lipgloss.Color("205")).Bold(true)
	dimStyle      = lipgloss.NewStyle().Foreground(lipgloss.Color("241"))
	errStyle      = lipgloss.NewStyle().Foreground(lipgloss.Color("196"))
)

func (m model) View() tea.View {
	var b strings.Builder
	v := tea.NewView(fmt.Sprintf("\n\n   HI. Open program...", m))
	v.AltScreen = true

	if m.input.Focused() || len(m.results) == 0 {
		b.WriteString(m.input.View() + "\n\n")
	} else {
		b.WriteString("\n\n")
	}

	if m.loading {
		b.WriteString(fmt.Sprintf("Loading results...%s \n", m.spinner.View()))
		v.SetContent(b.String())
		return v
	}

	if m.err != nil {
		b.WriteString(errStyle.Render(m.err.Error()) + "\n")
		v.SetContent("")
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
		b.WriteString(fmt.Sprintf("%s%s %s\n", cursor, title, status))
	}

	if m.selected != "" {
		b.WriteString("\n" + selectedStyle.Render(m.selected) + "\n")
	}

	if len(m.chapters) > 0 {
		b.Reset()

		for i, chapter := range m.chapters {
			cursor := " "
			title := chapter.DisplayDescription()
			pages := dimStyle.Render("[ Pages: ", string(chapter.Attributes.Pages), "]")

			if m.cursor == i && !m.input.Focused() {
				cursor = "> "
				title = selectedStyle.Render(title)
			}
			b.WriteString(fmt.Sprintf("%s%s %s\n", cursor, title, pages))
		}
		v.SetContent(b.String())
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
