package service

import (
	"testing"

	"quickdesk/signaling/internal/models"
)

func TestDisplayNames(t *testing.T) {
	d := &models.Device{RestaurantName: "PURE Thai Cookhouse", StationName: "Main POS"}
	cases := []struct {
		own                 models.UserDevice
		restaurant, station string
	}{
		{models.UserDevice{}, "PURE Thai Cookhouse", "Main POS"},
		{models.UserDevice{StationName: "Front Counter"}, "PURE Thai Cookhouse", "Front Counter"},
		{models.UserDevice{RestaurantName: "PURE Thai Queens", StationName: "Bar"}, "PURE Thai Queens", "Bar"},
	}
	for _, c := range cases {
		if r, s := DisplayNames(d, c.own); r != c.restaurant || s != c.station {
			t.Errorf("DisplayNames(%+v) = %q, %q; want %q, %q", c.own, r, s, c.restaurant, c.station)
		}
	}
}
