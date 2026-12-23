import CoreGraphics
import Foundation
import IsletPlay

// One made-up hand for each of the 32 ways of having fingers out (from scripts/train_fingers.py, other ones than it was trained
// on), and checks of everything between the camera and the gesture (DESIGN.md §31)

private enum MadeUp {
    /// Fingers as bits, 1 = a right hand or -1 = a left one, 21 joints in the picture ×100, the same in space ×1000
    static let hands = [
        "0 -1 -4 1 38 -14 53 -39 55 -55 53 -65 35 -87 51 -92 54 -63 45 -58 13 -97 38 -114 39 -82 27 -58 -5 -94 7 -67 16 -36 2 -38 -25 -75 -13 -61 -13 -45 -20 -33 1 -2 -4 28 -15 -9 54 -36 -22 49 -45 -35 41 -50 -47 31 -69 -37 42 -84 -59 47 -51 -53 47 -44 -33 16 -89 -21 34 -94 -72 30 -55 -75 28 -48 -60 -2 -71 -42 17 -55 -81 10 -26 -88 9 -31 -40 -20 -55 -51 -19 -43 -78 -8 -34 -69 -17 -35 -44",
        "1 1 -2 3 0 -41 13 -80 15 -111 19 -133 -31 -98 -57 -134 -62 -130 -67 -127 -46 -82 -68 -100 -61 -85 -43 -70 -64 -62 -70 -69 -59 -48 -50 -29 -73 -35 -85 -52 -71 -34 -61 -16 0 -4 -2 1 -37 8 10 -75 3 17 -100 -4 17 -120 -7 -22 -80 -29 -50 -115 -11 -56 -120 -9 -53 -123 15 -42 -67 -28 -62 -91 -13 -54 -73 -2 -45 -62 4 -55 -54 -29 -67 -62 -1 -61 -42 8 -49 -25 18 -66 -36 -26 -72 -50 -3 -65 -28 7 -54 -13 2",
        "2 1 -1 -1 26 19 41 46 18 53 -27 64 5 83 5 131 1 151 5 156 -19 79 -23 71 -12 45 6 27 -46 72 -51 97 -42 77 -39 51 -58 49 -43 20 -34 10 -42 18 -1 -5 4 25 12 -10 37 37 -44 15 47 -63 -21 59 -93 3 73 -44 0 95 -62 6 119 -76 4 119 -101 -20 75 -55 -21 60 -84 0 35 -69 -3 23 -67 -28 52 -29 -39 75 -71 -30 58 -70 -27 41 -90 -50 42 -29 -36 24 -50 -36 8 -37 -35 24 -38",
        "3 -1 1 -1 40 0 72 14 101 29 122 42 63 -22 75 -41 86 -52 96 -58 50 -44 90 -74 94 -73 82 -57 38 -52 61 -73 56 -63 38 -48 16 -58 45 -77 47 -79 42 -79 5 -1 -2 35 -4 6 69 16 11 97 26 13 114 44 18 65 -19 53 83 -40 88 100 -55 101 107 -65 115 55 -43 67 91 -77 61 89 -70 33 78 -56 33 37 -53 49 62 -66 20 45 -56 9 29 -47 12 17 -56 40 44 -78 60 49 -77 46 36 -74 18",
        "4 1 -5 4 -44 13 -37 -7 -82 -33 -68 -67 -77 -63 -104 -68 -73 -61 -59 -58 -67 -72 -75 -94 -96 -120 -81 -129 -46 -73 -24 -89 8 -84 19 -47 -15 -87 -14 -104 2 -75 -5 -73 -6 -4 -4 -33 1 -30 -45 -6 -67 -64 -36 -53 -71 -61 -92 -64 -40 -25 -74 -50 -85 -76 -40 -80 -38 -57 -76 -51 -63 -23 -50 -74 -53 -71 -116 -77 -70 -109 -119 -33 -59 -5 -23 -75 -83 -8 -63 -88 6 -27 -53 -16 -73 -20 -6 -95 -15 9 -68 -47 -5 -60 -18",
        "5 1 2 4 17 -18 25 -45 21 -51 21 -57 -16 -52 1 -37 12 -23 11 -29 -32 -43 -33 -48 -42 -49 -41 -49 -43 -22 -25 -5 -16 1 -26 0 -55 -8 -45 -5 -36 6 -33 9 3 -3 1 19 -18 29 24 -45 47 23 -57 75 22 -61 101 -20 -57 79 -1 -44 114 11 -30 98 14 -32 73 -32 -46 80 -44 -48 112 -45 -58 126 -43 -56 158 -45 -26 66 -25 -5 85 -20 0 70 -23 -3 55 -57 -15 57 -47 -3 86 -39 7 70 -33 10 60",
        "6 -1 2 -3 34 -31 30 -67 0 -100 -21 -115 33 -87 28 -129 22 -148 29 -159 1 -82 13 -117 9 -142 16 -163 -12 -78 -15 -120 -25 -113 -27 -84 -37 -60 -46 -85 -37 -64 -32 -52 3 -4 -10 23 -36 7 26 -51 7 16 -88 1 -20 -111 20 29 -75 19 15 -117 42 22 -132 21 24 -157 38 8 -76 40 9 -111 53 17 -134 61 11 -148 64 -15 -76 60 -16 -106 25 -21 -101 9 -26 -85 -12 -31 -46 27 -28 -76 17 -32 -66 -1 -35 -44 15",
        "7 -1 1 3 -7 39 -3 80 -17 91 -27 107 54 76 73 83 78 93 96 106 65 56 103 71 116 90 124 103 71 47 93 81 80 92 58 70 85 35 69 59 62 41 55 19 -2 1 -8 -4 38 20 -5 71 22 -17 83 33 -23 108 40 47 68 23 69 76 49 86 89 51 96 109 46 64 49 16 90 71 47 121 78 55 128 94 49 67 42 20 90 78 1 65 76 -10 51 58 -17 68 19 2 67 51 -24 53 41 -25 47 15 -11",
        "8 1 0 -5 -32 -23 -45 -43 -69 -71 -68 -92 -45 -55 -56 -91 -58 -80 -49 -66 -25 -62 -34 -98 -33 -90 -30 -73 -16 -74 -16 -101 -14 -126 -28 -136 12 -68 6 -106 0 -106 1 -90 1 0 20 -30 -24 -4 -40 -43 17 -57 -66 12 -62 -81 10 -47 -52 44 -50 -84 40 -53 -70 -15 -44 -65 10 -22 -64 66 -44 -98 24 -35 -83 3 -39 -61 4 -3 -67 43 -12 -106 63 -27 -122 57 -19 -143 47 7 -64 43 -4 -103 52 3 -92 39 -1 -80 30",
        "9 -1 1 -1 15 -39 12 -70 7 -99 4 -122 -31 -89 -24 -129 6 -120 14 -96 -44 -94 -23 -125 -1 -105 -1 -85 -54 -64 -63 -115 -59 -153 -56 -172 -55 -53 -46 -80 -33 -64 -29 -48 -3 1 -4 9 -36 4 11 -65 11 5 -87 8 7 -109 -9 -26 -78 -6 -21 -107 -37 5 -95 -46 9 -85 -24 -42 -75 -31 -21 -98 -56 -3 -83 -49 -1 -69 -44 -37 -55 -44 -48 -93 -64 -46 -113 -79 -43 -131 -96 -46 -42 -54 -36 -58 -67 -25 -50 -66 -22 -39 -63",
        "10 1 -12 -5 7 -36 -6 -62 -3 -88 -60 -68 -2 -115 1 -145 -11 -175 -3 -187 -26 -90 -57 -96 -58 -94 -42 -78 -50 -88 -72 -113 -81 -145 -78 -153 -45 -47 -61 -58 -50 -41 -55 -22 -2 -7 26 -3 -44 -5 11 -65 6 -12 -67 -16 -55 -65 9 -9 -102 -21 1 -119 -27 -1 -145 -19 12 -164 -46 -23 -67 -22 -43 -114 -6 -33 -78 -1 -38 -69 43 -30 -67 -51 -51 -91 -71 -62 -99 -86 -74 -134 -79 -75 -46 -33 -56 -63 -17 -51 -43 -21 -51 -18 -31",
        "11 -1 -1 1 9 -41 23 -72 24 -95 31 -115 -13 -91 -23 -121 -26 -141 -32 -155 -31 -80 -49 -115 -48 -100 -37 -81 -48 -66 -64 -104 -72 -128 -83 -143 -59 -47 -70 -73 -67 -56 -58 -40 1 2 7 9 -38 -7 20 -65 -1 27 -86 10 28 -105 13 -8 -89 27 -24 -124 44 -28 -145 54 -30 -154 53 -32 -79 29 -48 -102 3 -40 -87 -16 -32 -72 -13 -49 -66 35 -65 -101 33 -70 -128 44 -79 -141 34 -58 -51 24 -68 -67 6 -62 -52 -6 -55 -36 -7",
        "12 -1 4 -4 28 -30 37 -48 53 -69 65 -79 19 -89 40 -104 52 -84 37 -66 5 -103 14 -148 28 -172 43 -186 -16 -96 -17 -141 -18 -170 -19 -193 -32 -83 -8 -107 0 -86 -1 -69 4 0 5 29 -27 13 32 -40 0 47 -61 0 56 -71 -12 19 -82 23 41 -100 8 46 -74 -1 39 -60 12 3 -93 8 13 -128 9 24 -151 -3 32 -166 -12 -16 -88 8 -16 -126 4 -15 -153 23 -16 -172 19 -31 -73 -22 -6 -90 -36 2 -73 -36 0 -61 -39",
        "13 1 7 -4 -26 -37 -47 -62 -63 -103 -55 -125 -18 -102 -40 -118 -53 -100 -48 -81 12 -101 9 -146 1 -169 0 -196 21 -85 16 -117 14 -154 16 -172 39 -80 20 -95 18 -69 18 -47 5 3 -5 -31 -35 -14 -50 -63 17 -54 -84 4 -49 -110 -2 -12 -92 22 -31 -104 -11 -39 -81 -9 -45 -69 -23 15 -90 4 3 -127 -11 10 -158 -14 0 -171 -30 20 -79 -2 20 -109 -25 14 -133 -46 14 -146 -20 34 -65 -27 23 -79 -41 18 -57 -55 17 -36 -47",
        "14 -1 -12 2 27 -1 31 -24 33 -67 20 -90 70 -56 97 -104 121 -122 124 -138 66 -83 82 -125 90 -149 95 -162 49 -100 68 -133 78 -160 85 -185 14 -90 3 -95 -6 -81 -14 -68 2 -5 8 26 -2 -36 31 -27 -47 31 -44 -55 5 -71 -62 62 -57 -16 89 -80 -43 89 -92 -70 86 -105 -86 47 -70 -31 66 -104 -51 71 -113 -72 74 -137 -96 41 -80 -15 63 -114 -30 68 -137 -42 79 -145 -72 14 -83 -17 6 -85 -46 -16 -68 -35 -12 -49 -44",
        "15 1 -1 1 -21 -37 -50 -64 -52 -82 -57 -100 6 -87 10 -132 6 -162 5 -182 27 -92 28 -136 29 -148 27 -173 39 -76 50 -117 59 -152 64 -166 50 -71 53 -104 49 -84 44 -72 -1 -3 4 -16 -33 -12 -37 -51 25 -48 -81 21 -51 -90 43 0 -90 30 13 -123 40 9 -146 36 10 -173 39 24 -79 5 23 -122 50 26 -146 58 29 -160 66 34 -72 19 45 -110 6 52 -138 22 67 -142 -7 44 -68 3 46 -91 -24 36 -81 -9 39 -54 -22",
        "16 1 2 1 24 -9 38 -6 47 11 47 32 17 -1 45 10 40 5 39 -2 8 18 32 36 48 41 40 32 -5 27 30 52 42 52 31 45 -13 44 -12 50 -12 61 -9 65 3 -1 6 27 -7 19 41 -7 42 47 9 75 50 32 77 16 -2 77 46 12 68 47 7 50 42 -1 42 3 14 74 32 41 85 50 39 74 44 33 60 -4 30 69 30 51 68 44 56 42 33 42 36 -17 43 56 -13 59 81 -13 63 94 -10 72 107",
        "17 -1 -5 1 34 -37 22 -71 58 -99 64 -134 -29 -108 -19 -154 -34 -129 -22 -121 -38 -99 -41 -97 -24 -58 -27 -55 -64 -71 -73 -97 -42 -65 -32 -57 -64 -53 -81 -92 -81 -104 -96 -108 -5 12 -10 2 -39 5 31 -60 -47 52 -84 -47 63 -88 -28 -14 -87 -18 -32 -123 -48 -18 -120 -90 -22 -98 -62 -32 -79 -3 -38 -87 -66 -27 -55 -39 -13 -48 -33 -70 -60 -16 -54 -87 -53 -46 -59 -94 -36 -56 -60 -54 -49 3 -80 -68 16 -80 -84 14 -90 -107 12",
        "18 1 0 2 42 -23 45 -40 57 -79 42 -92 35 -75 64 -119 82 -139 91 -156 13 -88 33 -116 31 -86 30 -69 -5 -90 14 -126 15 -114 18 -88 -27 -91 -36 -123 -43 -146 -47 -164 -2 5 -4 35 -21 -6 42 -37 0 51 -74 1 39 -83 11 29 -60 -53 51 -100 -59 70 -121 -56 77 -134 -44 12 -78 -47 37 -101 -13 31 -77 14 25 -63 -5 -10 -82 -37 9 -108 -30 14 -100 5 16 -81 19 -24 -79 -32 -32 -109 -31 -38 -127 -26 -45 -147 -27",
        "19 -1 4 -2 -40 -4 -78 -1 -94 6 -119 -23 -60 60 -96 100 -93 107 -104 135 -57 85 -93 116 -94 105 -101 83 -33 90 -64 73 -61 62 -37 70 -39 87 -45 112 -50 140 -40 157 -2 -3 13 -47 -1 24 -71 2 13 -100 -11 24 -128 -7 -1 -58 63 22 -88 92 7 -100 110 63 -111 120 28 -62 76 -2 -69 98 -2 -86 79 0 -71 60 -30 -45 72 -25 -62 75 -59 -40 49 -20 -35 30 3 -14 72 -29 -26 105 -10 -35 125 -42 -48 121 -30",
        "20 -1 1 0 -31 18 -43 40 -64 66 -61 89 -16 65 -48 81 -46 60 -33 45 -2 87 -25 121 -37 138 -48 149 7 84 -6 123 -29 126 -45 125 19 82 5 111 -11 125 -27 139 -1 -2 -3 -26 17 23 -43 36 32 -66 66 42 -59 91 42 -15 63 48 -49 83 33 -43 55 30 -32 45 26 -7 87 38 -28 119 50 -39 142 62 -44 155 62 5 84 14 -6 118 30 -26 119 17 -39 110 1 19 78 14 2 105 12 -6 118 10 -22 131 15",
        "21 1 -3 -1 -12 -39 -46 -59 -63 -80 -87 -96 3 -73 7 -101 7 -103 8 -106 18 -65 34 -95 42 -109 44 -125 30 -42 42 -89 50 -99 44 -94 55 -40 64 -67 62 -69 64 -91 -4 -2 1 -19 -36 10 -41 -59 16 -64 -74 18 -79 -91 35 3 -66 71 8 -106 73 15 -104 67 3 -97 33 25 -68 54 38 -90 85 37 -112 112 48 -123 119 33 -50 64 47 -80 48 40 -78 31 47 -81 7 44 -35 50 59 -58 56 59 -82 69 69 -95 57",
        "22 1 -4 1 -23 -34 -24 -60 14 -94 38 -112 -4 -92 6 -123 11 -146 14 -167 23 -97 42 -135 53 -157 63 -179 39 -72 53 -110 47 -104 43 -92 57 -67 80 -91 94 -105 102 -124 -3 1 -2 -22 -27 -14 -15 -54 -13 13 -83 -11 37 -99 -3 -4 -90 27 4 -118 44 8 -144 41 15 -163 45 22 -89 25 35 -128 37 52 -148 27 58 -172 39 36 -70 21 45 -104 9 46 -93 -16 38 -79 -22 52 -64 16 72 -89 19 86 -99 10 98 -110 -1",
        "23 1 1 4 -17 -17 -55 -49 -77 -68 -93 -78 -28 -89 -38 -133 -57 -138 -53 -166 -5 -83 -5 -138 -16 -169 -13 -189 19 -96 19 -111 17 -88 13 -71 36 -80 37 -118 34 -132 31 -152 3 -7 -1 -19 -20 -16 -45 -45 -7 -68 -69 -8 -85 -70 -39 -27 -78 -15 -35 -110 -22 -43 -115 -63 -41 -136 -56 -4 -90 -3 -9 -131 -11 -4 -152 5 -8 -160 -20 17 -84 -1 18 -97 -41 10 -76 -24 6 -66 -22 36 -75 -12 32 -103 -30 24 -114 -8 28 -120 -19",
        "24 1 0 -2 25 -31 16 -57 -4 -78 -14 -97 55 -87 31 -106 27 -79 26 -66 39 -85 38 -133 20 -120 15 -101 17 -83 19 -126 10 -159 11 -180 -2 -76 8 -102 7 -117 8 -132 0 -2 1 20 -26 20 13 -56 19 -4 -69 9 -10 -83 -9 50 -73 -1 28 -95 11 23 -76 15 23 -61 15 36 -71 -22 35 -112 -29 17 -104 -9 14 -88 -6 12 -70 -32 16 -106 -44 16 -133 -50 12 -145 -51 1 -61 -35 3 -80 -60 2 -95 -70 2 -104 -74",
        "25 1 -1 6 -10 -45 -20 -68 -25 -104 -33 -126 -19 -86 7 -111 -1 -92 -11 -73 8 -75 34 -120 36 -108 21 -81 19 -66 22 -104 30 -118 35 -137 45 -52 40 -72 41 -101 53 -119 2 0 6 -6 -35 1 -27 -64 -13 -31 -93 -18 -17 -106 -5 -13 -85 21 9 -97 11 9 -85 -4 -9 -75 13 5 -72 31 26 -114 33 44 -96 12 30 -78 22 25 -64 51 29 -102 58 36 -122 59 37 -139 78 35 -56 44 45 -85 63 41 -98 55 48 -110 66",
        "26 1 0 -3 25 -31 27 -64 11 -87 -11 -103 -14 -97 -25 -143 -29 -180 -30 -198 -22 -93 -14 -128 6 -131 14 -116 -34 -87 -52 -116 -63 -136 -66 -155 -43 -69 -40 -94 -51 -116 -36 -136 3 -2 1 16 -29 -6 23 -51 0 9 -80 -4 -13 -96 -3 -17 -87 -24 -22 -124 -43 -30 -151 -43 -18 -163 -48 -24 -78 -9 -17 -126 -14 5 -121 4 16 -98 21 -27 -77 11 -51 -105 0 -61 -122 7 -68 -135 29 -34 -68 31 -40 -94 48 -41 -112 57 -44 -132 80",
        "27 1 -2 1 36 -3 74 -21 103 -39 130 -50 100 3 142 15 163 18 184 23 106 13 110 39 85 35 71 25 72 25 114 52 132 65 146 79 72 41 97 55 114 67 135 81 -3 -1 2 30 -1 -23 61 -19 -48 88 -32 -58 109 -45 -53 91 -1 -4 130 16 8 149 19 15 172 26 8 96 14 20 97 38 3 77 27 -6 62 21 1 69 26 28 102 47 17 122 64 9 132 69 7 65 41 41 93 54 41 110 66 37 126 78 28",
        "28 1 1 6 14 -47 32 -62 56 -85 60 -94 41 -69 72 -87 70 -86 51 -73 69 -50 108 -76 125 -96 142 -102 71 -34 93 -54 103 -67 121 -77 70 -15 97 -32 112 -43 133 -48 3 1 1 7 -32 1 32 -55 8 52 -75 10 52 -85 0 39 -67 30 64 -88 8 65 -76 -2 48 -66 -7 60 -54 38 101 -75 47 126 -90 41 140 -99 38 71 -31 35 89 -54 59 106 -69 67 121 -79 89 65 -14 32 94 -28 33 107 -42 44 125 -55 28",
        "29 1 -1 2 37 -18 60 -45 83 -59 108 -83 82 -39 117 -24 108 -22 89 -25 81 -18 115 -19 148 -14 161 -5 76 -2 113 4 140 8 154 5 61 9 86 23 103 26 116 37 -1 2 0 27 -11 -20 56 -39 -31 74 -55 -28 90 -67 -30 83 -39 24 105 -26 17 96 -18 -3 80 -23 8 78 -16 40 114 -16 37 139 -10 35 155 -9 27 75 -3 46 113 0 68 137 3 68 157 8 78 60 9 60 84 28 54 102 28 55 118 35 51",
        "30 1 3 -1 0 -35 -22 -46 -43 -62 -69 -67 -36 -88 -54 -117 -62 -137 -70 -143 -56 -76 -80 -101 -97 -120 -108 -129 -75 -58 -104 -96 -121 -113 -133 -132 -74 -39 -110 -60 -123 -74 -141 -77 -1 4 -3 1 -30 21 -18 -45 45 -42 -63 58 -66 -67 46 -34 -82 16 -56 -112 28 -60 -133 34 -68 -135 44 -55 -64 9 -73 -96 22 -91 -114 18 -102 -122 30 -66 -53 9 -91 -88 1 -107 -105 3 -125 -117 3 -66 -41 -4 -97 -58 8 -112 -66 16 -126 -71 20",
        "31 1 0 -3 15 13 30 9 36 7 41 8 -23 3 -40 5 -47 7 -56 12 -45 16 -53 34 -54 46 -60 59 -54 20 -65 40 -73 55 -81 60 -68 33 -75 38 -86 44 -92 48 3 4 -2 16 12 26 30 13 55 40 10 78 47 5 84 -25 4 63 -42 3 93 -57 9 113 -63 10 109 -52 13 80 -61 36 100 -65 52 114 -67 64 114 -56 23 49 -71 44 72 -84 59 80 -88 71 101 -65 30 43 -88 39 60 -89 45 76 -101 51 90",
    ]

    static let all: [(fingers: UInt8, side: ScreenSide, picture: [CGPoint], space: [SIMD3<Float>])] = hands.map { line in
        let v = line.split(separator: " ").map { Int($0)! }
        var picture: [CGPoint] = [], space: [SIMD3<Float>] = []
        for i in 0 ..< 21 {
            picture.append(CGPoint(x: Double(v[2 + i * 2]) / 100, y: Double(v[3 + i * 2]) / 100))
            let b = 44 + i * 3
            space.append(SIMD3<Float>(Float(v[b]), Float(v[b + 1]), Float(v[b + 2])) / 1000)
        }
        return (UInt8(v[0]), v[1] > 0 ? .right : .left, picture, space)
    }
}

/// `h` in a picture: the wrist at `at` (picture coordinates), the palm `size` picture heights long
private func seen(_ h: (fingers: UInt8, side: ScreenSide, picture: [CGPoint], space: [SIMD3<Float>]), _ at: CGPoint, _ size: CGFloat, _ aspect: CGFloat, id: Int = 1) -> BodyFrame.Hand {
    let wrist = h.picture[0]
    let points = h.picture.map { (q: CGPoint) -> CGPoint in
        let x: CGFloat = (q.x - wrist.x) * size / aspect, y: CGFloat = (q.y - wrist.y) * size
        return CGPoint(x: at.x + x, y: at.y + y)
    }
    var o = BodyFrame.Hand(points: points, side: h.side, id: id)
    o.world = h.space
    return o
}

func selfTestHands() {
    testReading()
    testClass()
    testPlaying()
}

private let aspect: CGFloat = 16.0 / 9

private func frame(_ t: Double, shoulders: Bool = false, _ hands: [BodyFrame.Hand]) -> BodyFrame {
    var f = BodyFrame(time: t, aspect: aspect)
    f.face = .init(center: CGPoint(x: 0.5, y: 0.42), height: 0.32)
    if shoulders {
        f.left.shoulder = CGPoint(x: 0.5 - 0.27 / aspect, y: 0.79)
        f.right.shoulder = CGPoint(x: 0.5 + 0.27 / aspect, y: 0.79)
    }
    f.hands = hands
    return f
}

private func testReading() {
    // The trained network is there and gets the four long fingers of every combination
    do {
        var bad: [String] = []
        for h in MadeUp.all {
            guard let s = HandShape(picture: seen(h, CGPoint(x: 0.6, y: 0.7), 0.2, aspect).points, aspect: aspect) else { bad.append("no shape"); continue }
            let got = FingerReading(s, world: h.space, side: h.side).out.enumerated().reduce(UInt8(0)) { $1.element > 0.5 ? $0 | 1 << UInt8($1.offset) : $0 }
            if got >> 1 != h.fingers >> 1 { bad.append(String(h.fingers, radix: 2) + "→" + String(got, radix: 2)) }
        }
        check("play-fingers", MadeUp.all.count == 32 && bad.isEmpty, bad.isEmpty ? "all 32 combinations, left and right hands" : bad.joined(separator: ", "))
    }

    // Shoulders that are found in one picture and not in the next don't make a resting hand jump
    do {
        let h = MadeUp.all.first { $0.fingers == 0b00110 }!
        var m = MirrorReader(), low = CGFloat.infinity, high = -CGFloat.infinity, signs = 0, last: HandSign?
        for n in 0 ..< 240 {
            let s = m.read(frame(Double(n) / 30, shoulders: n < 60 || (n / 4) % 2 == 0, [seen(h, CGPoint(x: 0.5 + h.side.sign * 0.2, y: 0.72), 0.2, aspect)]))
            guard n > 60, let now = s.hand(h.side) else { continue }
            (low, high) = (min(low, now.at.y), max(high, now.at.y))
            if now.sign != last { signs += 1; last = now.sign }
        }
        check("play-steady", high - low < 0.06 && signs == 1 && last.map { $0.fingers >> 1 == 0b0011 } == true,
              "shoulders come and go: the hand moves by \(String(format: "%.2f", Double(high - low))), \(signs - 1) changes of the gesture")
    }

    // One misread picture in six, a hand lost for a moment and found again: the gesture stays
    do {
        let h = MadeUp.all.first { $0.fingers == 0b00110 }!, wrong = MadeUp.all.first { $0.fingers == 0b11110 && $0.side == h.side } ?? MadeUp.all.first { $0.side == h.side && $0.fingers == 0 }!
        var m = MirrorReader(), changes = 0, last: HandSign?, without = 0
        for n in 0 ..< 300 {
            let at = CGPoint(x: 0.5 + h.side.sign * 0.2, y: 0.72), gone = n % 50 > 44
            let s = m.read(frame(Double(n) / 30, gone ? [] : [seen(n % 6 == 3 ? wrong : h, at, 0.2, aspect)]))
            guard n > 15 else { continue }
            guard let sign = s.hand(h.side)?.sign else { without += 1; continue }
            if let last, last != sign { changes += 1 }
            last = sign
        }
        check("play-misread", changes == 0 && without == 0, "every sixth picture misread, 0.17 s without a hand now and then: \(changes) changes, \(without) pictures without a gesture")
    }

    // Whose hand it is when others are in the picture
    do {
        let me = CGPoint(x: 400, y: 500), other = CGPoint(x: 900, y: 300)
        let cases: [(String, Bool, Bool)] = [
            ("mine, my wrist not found, somebody behind", HandOwner(face: 200, own: [], others: [other]).mine(me, palm: 150), true),
            ("mine, my wrist found elsewhere", HandOwner(face: 200, own: [CGPoint(x: 100, y: 700)], others: [other]).mine(me, palm: 150), true),
            ("at the end of the other's arm", HandOwner(face: 200, own: [CGPoint(x: 100, y: 700)], others: [other]).mine(CGPoint(x: 930, y: 310), palm: 150), false),
            ("mine in front of the other's wrist", HandOwner(face: 200, own: [CGPoint(x: 905, y: 305)], others: [other]).mine(CGPoint(x: 903, y: 303), palm: 150), true),
            ("far too small for me", HandOwner(face: 200, own: [], others: []).mine(me, palm: 40), false),
            ("nobody's face", HandOwner(face: nil, own: [], others: []).mine(me, palm: 40), true),
        ]
        let bad = cases.filter { $0.1 != $0.2 }.map(\.0)
        check("play-whose-hand", bad.isEmpty, bad.isEmpty ? "\(cases.count) cases" : "wrong: " + bad.joined(separator: ", "))
    }
}

/// It shows its gestures, a made-up person does each one a second late, and it learns that person's hand
private func testClass() {
    /// The hand this person has for a gesture. For nine it is one that the trained reader takes for something else
    func hand(_ s: HandSign) -> (fingers: UInt8, side: ScreenSide, picture: [CGPoint], space: [SIMD3<Float>]) {
        MadeUp.all[s.own == .nine ? 0b01010 : s.pinch ? 0b11101 : Int(s.fingers)]
    }
    func picture(_ t: Double, _ s: HandSign?) -> BodyFrame {
        frame(t, s.map { let h = hand($0); return [seen(h, CGPoint(x: 0.5 + h.side.sign * 0.2, y: 0.72), 0.2, aspect, id: 1 + Int(h.fingers))] } ?? [])
    }
    func attend(_ seconds: Double, _ person: (_ at: Int, _ t: Double) -> HandSign?) -> (puppet: Puppet, time: Double) {
        var p = Puppet(), r = MirrorReader(), t = 0.0, at = 0
        p.step(0)
        for _ in 0 ..< 30 { t += 1.0 / 30; p.mirror = r.read(picture(t, nil)); p.step(t) }
        p.teach()
        var since = t
        while let l = p.lesson, t < seconds {
            if l.at != at { (at, since) = (l.at, t) }
            t += 1.0 / 30
            p.mirror = r.read(picture(t, person(l.at, t - since)))
            p.step(t)
        }
        return (p, t)
    }
    let list = HandClass.list
    do {
        let c = attend(120) { at, t in t > 1 ? list[at] : at > 0 ? list[at - 1] : nil }
        let m = c.puppet.memory
        var r = MirrorReader(memory: m), wrong: [String] = [], t = 0.0
        for s in list where !s.pinch {
            var got: HandSign?
            for _ in 0 ..< 30 { t += 1.0 / 30; got = r.read(picture(t, s)).hand(hand(s).side)?.sign }
            // Seven is a hand the reader knows already here (thumb, index and middle finger): that one may stay as it is
            let right = s.own == .nine ? got?.own == .nine : got.map { $0.fingers >> 1 == s.fingers >> 1 } ?? false
            if !right { wrong.append("\(s.name)→\(got?.name ?? "none")") }
        }
        check("play-class", m.count >= 12 && m.after > m.before && m.helps(HandSign(own: .nine)) && wrong.isEmpty && c.time < 60,
              "\(m.count) gestures in \(Int(c.time)) s, \(m.before)% → \(m.after)% right; afterwards wrong: \(wrong.isEmpty ? "none" : wrong.joined(separator: ", "))")
        // It is kept, and it goes when it is told to forget
        let store = UserDefaults(suiteName: "islet-selftest-hand")!
        defer { store.removePersistentDomain(forName: "islet-selftest-hand") }
        var k = Keepsake()
        k.hand = m
        k.save(to: store)
        let back = Keepsake(from: store).hand, size = store.data(forKey: "play.hand")?.count ?? 0
        k.hand.forget()
        k.save(to: store)
        check("play-class-kept", back == m && size < 150_000 && Keepsake(from: store).hand.isEmpty && store.data(forKey: "play.hand") == nil,
              "\(size / 1000) KB, the same after loading, gone after forgetting")
    }
    // A raised open hand that does nothing is not a fist, a one or a two; and when nobody answers it gives up
    do {
        let lazy = attend(120) { _, _ in .open }, none = attend(120) { _, _ in nil }
        let wrong = list.filter { $0.own == nil && $0.fingers.nonzeroBitCount < 3 && lazy.puppet.memory.knows($0) }.map(\.name)
        check("play-class-idle", wrong.isEmpty && none.puppet.memory.isEmpty && none.time < 45,
              "an open hand taken for: \(wrong.isEmpty ? "nothing" : wrong.joined(separator: ", ")); with nobody answering it stops after \(Int(none.time)) s")
    }
}

private func testPlaying() {
    // A take keeps what the rules need
    do {
        var data = Data(), p = Player(7)
        let frames = p.frames(1)
        for f in frames { data.append(Take.line(f)) }
        let back = Take.frames(data)
        var a = MirrorReader(), b = MirrorReader(), off: CGFloat = 0
        for (x, y) in zip(frames, back) {
            let (s, t) = (a.read(x), b.read(y))
            for side in ScreenSide.allCases { if let u = s.hand(side), let v = t.hand(side) { off = max(off, hypot(u.at.x - v.at.x, u.at.y - v.at.y)) } else if (s.hand(side) == nil) != (t.hand(side) == nil) { off = 9 } }
        }
        check("play-take", back.count == frames.count && off < 0.01, "\(back.count) of \(frames.count) pictures, \(data.count / max(1, frames.count)) bytes each, hands off by at most \(String(format: "%.3f", Double(off)))")
    }

    // Rock paper scissors with people who sit close, move unevenly and are lost in a blur now and then
    do {
        let three = tryPlayers(150, strokes: 3, warm: false), next = tryPlayers(150, strokes: 2, warm: true), all = tryPlayers(150, strokes: 3, warm: true)
        check("play-rps-people", three.right >= 145 && next.right >= 145 && all.right >= 147 && three.wrong + next.wrong + all.wrong <= 1,
              "of 150 each: \(three.right) games begun with three strokes, \(all.right) once invited, \(next.right) rounds with two in a game; \(three.wrong + next.wrong + all.wrong) hands misread")
    }

    // An opening hand grows without coming closer: that is not a high five
    do {
        let fist = MadeUp.all.first { $0.fingers == 0 }!, open = MadeUp.all.first { $0.fingers == 31 && $0.side == fist.side } ?? MadeUp.all.first { $0.fingers == 31 }!
        var m = MirrorReader(), g = HandGames(), fives = 0
        for n in 0 ..< 180 {
            let t = Double(n) / 30, k = min(1, max(0, (t - 2) / 0.4)), h = k < 0.5 ? fist : open
            for e in g.read(m.read(frame(t, [seen(h, CGPoint(x: 0.5 + open.side.sign * 0.2, y: 0.72), 0.2 * (0.7 + 0.3 * k), aspect)]))) { if case .touch = e { fives += 1 } }
        }
        check("play-opening", fives == 0, "a fist that opens: \(fives) high fives")
    }
}
