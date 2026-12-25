package main

import "testing"

func TestNoNickReadsAsAll(t *testing.T) {
	for nick, taken := range map[string]bool{
		"all": true, "All": true, "all!": true, "all.": true, "ALL?x": true, "all..dev": true, "all.!": true,
		"allan": false, "all²": false, "all.dev": false, "all-hands": false, "robin": false,
	} {
		if badNick(nick) != taken {
			t.Errorf("badNick(%q) = %v, want %v", nick, !taken, taken)
		}
	}
}

func TestAnOldAllIsRenamed(t *testing.T) {
	st, err := OpenStore(testDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	// As an account made before the rule: written past badNick.
	for i, nick := range []string{"all", "All!", "All1", "allan"} {
		if _, err := st.db.Exec(`INSERT INTO users(id,nick,email,pass_hash,role,created_at) VALUES(?,?,?,?,?,?)`,
			"u_old"+string(rune('a'+i)), nick, nick+"@example.com", "x", "member", now()); err != nil {
			t.Fatal(err)
		}
	}
	if err := renameAll(st.db); err != nil {
		t.Fatal(err)
	}
	var left int
	st.db.QueryRow(`SELECT COUNT(*) FROM users WHERE nick IN ('all','All!')`).Scan(&left)
	var kept int
	st.db.QueryRow(`SELECT COUNT(*) FROM users WHERE nick IN ('All1','all2','all3','allan')`).Scan(&kept)
	if left != 0 || kept != 4 {
		t.Fatalf("left %d reading as @all, %d renamed or kept, want 0 and 4", left, kept)
	}
}
